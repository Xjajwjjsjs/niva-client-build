$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') { throw 'Only on disposable hosted Windows runners' }
$PSNativeCommandUseErrorActionPreference = $false
Set-Location C:\ncb
$env:CI='true'
$env:NODE_OPTIONS='--max_old_space_size=4096'
function MustRun([string]$Exe,[string[]]$Parameters) {
    & $Exe @Parameters >> C:\ncb\runner.log 2>&1
    if ($LASTEXITCODE -ne 0) {
        # Return only public compiler diagnostics. Never print the environment, a URL or a log file.
        $codes = Get-Content -LiteralPath C:\ncb\runner.log -Tail 90 |
            Where-Object {$_ -match '(?i)(error\[E\d+\]|error TS\d+|ERR_PNPM_|^error:|--> .*\.rs:|^Caused by:|^failed to|^\s*× )'} |
            Where-Object {$_ -notmatch '(?i)https?://|bearer|authorization|credential|token|password|secret|key=|::set-|##\['} |
            Select-Object -Last 14
        foreach ($entry in $codes) {
            $safe = ($entry -replace '[^a-zA-Z0-9_., :+()\[\]<>/\\-]','?') -replace '::',':'
            Write-Host ('Diagnostic ' + $safe.Substring(0,[Math]::Min(190,$safe.Length)))
        }
        throw "Tool failed $Exe"
    }
}
function AssertHash([string]$File,[string]$Digest) {
    if (!$Digest -or ((Get-FileHash -Algorithm SHA256 $File).Hash -ne $Digest)) {throw "Artifact mismatch $File"}
}
try {
    $job = Get-Content .\job.json -Raw | ConvertFrom-Json
    AssertHash 'source.tgz' $job.input
    New-Item -ItemType Directory -Path .\repo | Out-Null
    MustRun 'tar.exe' @('-xzf','source.tgz','-C','repo','--strip-components=1')
    Set-Location repo
    if ($job.patch) {
        foreach ($item in $job.patch.files.PSObject.Properties) { AssertHash $item.Name $item.Value.before }
        AssertHash 'C:\ncb\webdav-tls.patch' $job.patch.sha256
        MustRun 'git.exe' @('-c','core.autocrlf=false','apply','--check','C:\ncb\webdav-tls.patch')
        MustRun 'git.exe' @('-c','core.autocrlf=false','apply','C:\ncb\webdav-tls.patch')
        foreach ($item in $job.patch.files.PSObject.Properties) { AssertHash $item.Name $item.Value.after }
    }
    $triple='x86_64-pc-windows-msvc'
    if ((node.exe --version) -ne 'v26.15.0' -or (pnpm.cmd --version) -ne '12.29.0') {throw 'Unsupported tooling'}
    if ((Get-Content package.json -Raw | ConvertFrom-Json).version -ne $job.version) {throw 'Invalid version'}
    MustRun 'pnpm.cmd' @('install','--frozen-lockfile')
    MustRun 'pnpm.cmd' @('run','prebuild',$triple)
    foreach ($e in $job.expected.PSObject.Properties) {
        AssertHash $e.Name $e.Value
    }
    AssertHash "$env:APPDATA\Local\NSIS\SimpleSC.dll" $job.plugin
    # The upstream updater signing key is not available to independent builders.
    # Limit Tauri to the normal NSIS installer without generating the separate updater artifact.
    $original='src-tauri/packages/windows/installer.nsi'
    $packed='src-tauri/packages/windows/installer-lzma128.nsi'
    AssertHash $original 'd6796e85dad64ac3b498ecc5aded24c4c5a49e644a4fc7a5291bca703f854032'
    if (Test-Path $packed) {throw 'Unexpected template exists'}
    $line='  SetCompressor /SOLID "{{compression}}"'
    $config=[IO.File]::ReadAllText((Resolve-Path $original).Path).Replace($line, $line + "`n  SetCompressorDictSize 128")
    [IO.File]::WriteAllText((Join-Path $PWD.Path $packed),$config,[Text.UTF8Encoding]::new($false))
    AssertHash $packed 'e7332156ab77b6a47aac9bbf3810b34a86a446bde19786eefcd29911c21296fb'
    '{"bundle":{"createUpdaterArtifacts":false,"windows":{"nsis":{"template":"./packages/windows/installer-lzma128.nsi"}}}}' | Set-Content -Encoding ascii C:\ncb\bundle.json
    MustRun 'pnpm.cmd' @('tauri','build','--target',$triple,'--bundles','nsis','--config','C:\ncb\bundle.json','--','--locked')
    if ($job.patch) {foreach ($item in $job.patch.files.PSObject.Properties) { AssertHash $item.Name $item.Value.after }}
    AssertHash $packed 'e7332156ab77b6a47aac9bbf3810b34a86a446bde19786eefcd29911c21296fb'
    AssertHash $original 'd6796e85dad64ac3b498ecc5aded24c4c5a49e644a4fc7a5291bca703f854032'
    $result=@(Get-ChildItem "target\$triple\release\bundle\nsis\*-setup.exe")
    if ($result.Count -ne 1) {throw 'Missing or ambiguous installer'}
    Copy-Item $result[0].FullName C:\ncb\candidate.exe
    @{ok=$true;sha256=(Get-FileHash C:\ncb\candidate.exe).Hash;version=$job.version} | ConvertTo-Json -Compress | Set-Content -Encoding ascii C:\ncb\done.tmp
} catch {
    Write-Warning ('Stopped at line ' + $_.InvocationInfo.ScriptLineNumber)
    $_ | Out-File C:\ncb\runner.log -Append
    '{"ok":false}' | Set-Content -Encoding ascii C:\ncb\done.tmp
}
Move-Item C:\ncb\done.tmp C:\ncb\done.json
