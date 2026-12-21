$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') { throw 'Only on disposable hosted Windows runners' }
$PSNativeCommandUseErrorActionPreference = $false
Set-Location C:\ncb
$env:CI='true'
$env:NODE_OPTIONS='--max_old_space_size=4096'
function MustRun([string]$Exe,[string[]]$Parameters) {
    Write-Host ("Tool line " + $MyInvocation.ScriptLineNumber + " " + $Exe)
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
        foreach ($code in @('ERR_MODULE_NOT_FOUND','ERR_DLOPEN_FAILED','tsrs','Unsupported architecture','ETIMEDOUT','ENOTFOUND','ECONNRESET','MODULE_NOT_FOUND','ERR_PNPM','ELIFECYCLE','failed to bundle','LNK[0-9]+','failed to download','disk space','out of memory','file not found','cannot find module','CMake Error','beforeBuildCommand')) {
            if (Select-String -Path C:\ncb\runner.log -Pattern $code -Quiet) { Write-Host ('Diagnostic ' + $code) }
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
    $triple='aarch64-pc-windows-msvc'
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
    '{"bundle":{"createUpdaterArtifacts":false}}' | Set-Content -Encoding ascii C:\ncb\bundle.json
    MustRun 'pnpm.cmd' @('tauri','build','--target',$triple,'--bundles','nsis','--config','C:\ncb\bundle.json','--','--locked')
    if ($job.patch) {foreach ($item in $job.patch.files.PSObject.Properties) { AssertHash $item.Name $item.Value.after }}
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
