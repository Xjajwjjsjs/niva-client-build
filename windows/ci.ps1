# GPL-3.0. Only the host-side publisher can promote a returned result.
param([Parameter(Mandatory)][ValidateSet("prepare","build","test")][string]$Phase)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') { throw 'Only on disposable hosted Windows runners' }
if ($env:RUN_IDENTITY -cnotmatch '^[a-f0-9]{32}$') {throw 'Bad request'}
if ($env:MANIFEST_DIGEST -cnotmatch '^[a-f0-9]{64}$') {throw 'Bad digest'}
if ($env:RUNNER_ARCH -ne 'ARM64' -or [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ne 'Arm64') {throw 'Expected native Windows ARM64'}
$root = 'C:\ncb'
$manifest = Join-Path $PSScriptRoot 'job.json'
if ((Get-FileHash $manifest).Hash -ne $env:MANIFEST_DIGEST) {throw 'Manifest mismatch'}
$job = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
if (!$job.approved -or $job.commit -cnotmatch '^[a-f0-9]{40}$' -or $job.version -notmatch '^\d+\.\d+\.\d+$') {throw 'No reviewed build request'}
if ($Phase -eq 'prepare') {
    if (Test-Path $root) {throw 'Workspace not empty'}
    New-Item -ItemType Directory $root | Out-Null
    if ($job.previous) {
        if ($job.previousRun -notmatch '^[1-9][0-9]+$' -or $job.previous -notmatch '^[0-9a-f]{64}$') {throw 'No upgrade baseline'}
        "previous=$($job.previousRun)" | Add-Content $env:GITHUB_OUTPUT
    }
    Copy-Item $manifest "$root\job.json"
    if ($job.patch) {Copy-Item "$PSScriptRoot\..\patches\webdav-tls.patch" $root}
    $url = 'https://codeload.github.com/clash-verge-rev/clash-verge-rev/tar.gz/' + $job.commit
    Invoke-WebRequest -Uri $url -OutFile "$root\source.tgz" -MaximumRedirection 0
    if ((Get-FileHash "$root\source.tgz").Hash -ne $job.input) {throw 'Archive drift'}
    exit 0
}
if ($Phase -eq 'build') {
    & "$PSScriptRoot\build.ps1"
    $built = Get-Content "$root\done.json" -Raw | ConvertFrom-Json
    if (!$built.ok -or $built.version -ne $job.version) {throw 'Build failed'}
    Move-Item "$root\done.json" "$root\built.json"
    exit 0
}
$built = Get-Content "$root\built.json" -Raw | ConvertFrom-Json
$job.input = (Get-FileHash "$root\candidate.exe").Hash.ToLowerInvariant()
if (!$built.ok -or $job.input -ne $built.sha256) {throw 'Output changed'}
if ($job.previous) {Copy-Item "$root\previous\candidate.exe" "$root\old.exe"}
$job | ConvertTo-Json -Depth 10 | Set-Content -Encoding utf8 "$root\job.json"
Copy-Item "$PSScriptRoot\fixture.py" $root
& "$PSScriptRoot\test.ps1"
$test = Get-Content "$root\done.json" -Raw | ConvertFrom-Json
if (!$test.ok -or $test.sha256 -ne $job.input -or $test.version -ne $job.version -or !$test.core -or !$test.proxy -or !$test.service -or !$test.imported -or $test.upgrade -ne [bool]$job.previous -or $test.arch -ne 'arm64' -or $test.signature -ne 'NotSigned') {throw 'Test failed'}
if ((Get-FileHash "$root\candidate.exe").Hash -ne $job.input) {throw 'Candidate changed during test'}
$test | Add-Member -NotePropertyMembers @{
  source=$job.commit; workflow=$env:GITHUB_SHA; run=$env:GITHUB_RUN_ID; manifest=$env:MANIFEST_DIGEST; request=$env:RUN_IDENTITY
}
$test | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8 "$root\proof.json"
