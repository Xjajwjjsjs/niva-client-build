$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') { throw 'Only on disposable hosted Windows runners' }
$PSNativeCommandUseErrorActionPreference = $false
Set-Location C:\ncb
function WaitUntil([scriptblock]$Check) {
    Write-Host ("Checking test step at line " + $MyInvocation.ScriptLineNumber)
    foreach ($n in 1..60) { if (& $Check) {return}; Start-Sleep 2 }
    throw 'Test timed out'
}
function InstallClient([string]$File,[string]$Hash) {
    if ((Get-FileHash -Algorithm SHA256 $File).Hash -ne $Hash) {throw 'Digest mismatch'}
    Write-Host "Installing verified local installer"
    $p=Start-Process -FilePath $File -ArgumentList '/S','/D=C:\NivaClient' -Wait -PassThru
    if ($p.ExitCode -ne 0) {throw 'NSIS installation failed'}
    $exe = Get-Item C:\NivaClient\clash-verge.exe
    $bytes=[IO.File]::ReadAllBytes($exe.FullName)
    $header=[BitConverter]::ToUInt32($bytes,60)
    if ([BitConverter]::ToUInt16($bytes,$header+4) -ne 0xaa64) {throw 'Not ARM64'}
    return $exe
}
function RunProof($Exe,[bool]$Import) {
    Start-Process $Exe.FullName
    WaitUntil { Get-Process 'clash-verge' -ErrorAction SilentlyContinue | Where-Object {$_.MainWindowHandle -ne 0 -and $_.Responding} }
    # A visible WebView alone does not tell us that initial core configuration is complete.
    WaitUntil {
        $running = @(Get-Process 'verge-mihomo' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
        Get-NetTCPConnection -State Listen -LocalPort 7897 -ErrorAction SilentlyContinue | Where-Object { $running -contains $_.OwningProcess }
    }
    Start-Sleep -Seconds 12
    $profileDir=Join-Path $env:APPDATA 'io.github.clash-verge-rev.clash-verge-rev'
    if ($Import) {
        Start-Process 'clash://install-config?name=NIVA-Fixture&url=http%3A%2F%2F127.0.0.1%3A18080%2Ffixture'
    }
    WaitUntil { Get-Process 'verge-mihomo' -ErrorAction SilentlyContinue }
    WaitUntil { Select-String -Path .\fixture.log -Pattern 'SUBSCRIPTION OK' -Quiet }
    WaitUntil {
        (Test-Path "$profileDir\profiles.yaml") -and (Select-String -Path "$profileDir\profiles.yaml" -SimpleMatch '127.0.0.1:18080/fixture' -Quiet)
    }
    Write-Host 'Diagnostic persisted synthetic subscription'
    Start-Sleep -Seconds 4
    $render=Join-Path $profileDir 'clash-verge.yaml'
    if (Test-Path $render) {
        Write-Host ('Diagnostic runtime contains test route ' + [bool](Select-String -Path $render -Pattern 'NIVA-Fixture' -Quiet))
    }
    WaitUntil {
        $body = & curl.exe -fsS --max-time 4 --noproxy 'none.invalid' --proxy http://127.0.0.1:7897 http://192.0.2.33:18082/proof 2>$null
        $LASTEXITCODE -eq 0 -and $body -eq 'NIVA-LOOPBACK'
    }
}
try {
    $job=Get-Content job.json -Raw | ConvertFrom-Json
    if (!(Get-NetFirewallProfile | Where-Object Enabled) -or (Get-NetFirewallProfile | Where-Object { !$_.Enabled })) {throw 'Firewall disabled'}
    $apps = @('C:\ncb\candidate.exe','C:\ncb\old.exe','C:\NivaClient\clash-verge.exe',
        'C:\NivaClient\verge-mihomo.exe','C:\NivaClient\verge-mihomo-alpha.exe',
        'C:\NivaClient\resources\clash-verge-service.exe','C:\NivaClient\resources\clash-verge-service-install.exe')
    $apps += @(Get-ChildItem "${env:ProgramFiles(x86)}\Microsoft\EdgeWebView\Application\*\msedgewebview2.exe" | Select-Object -ExpandProperty FullName)
    # These disposable VMs allow local loopback. Require a live positive and negative control.
    $PSNativeCommandUseErrorActionPreference = $false
    $probe='C:\ncb\network-control.exe'
    Copy-Item -LiteralPath "$env:WINDIR\System32\curl.exe" -Destination $probe
    function RemoteControl {
        & $probe --head --noproxy '*' --max-time 8 --silent --output NUL https://github.com/
        return $LASTEXITCODE
    }
    if ((RemoteControl) -ne 0) {throw 'Network positive control failed'}
    $apps += @($probe,'C:\NivaClient\resources\clash-verge-service-uninstall.exe','C:\NivaClient\resources\enableLoopback.exe')
    foreach ($file in ($apps | Select-Object -Unique)) {
        $name='NIVA-' + [guid]::NewGuid().ToString()
        $rule=New-NetFirewallRule -Name $name -DisplayName $name -Direction Outbound -Action Block -Program $file -Profile Any -RemoteAddress Any -Enabled True
        $effective=Get-NetFirewallRule -Name $name -PolicyStore ActiveStore
        if (!$rule -or $effective.Enabled -ne 'True' -or $effective.Action -ne 'Block' -or $effective.Direction -ne 'Outbound') {throw 'App network restriction unavailable'}
    }
    if ((RemoteControl) -eq 0) {throw 'Network negative control failed'}
    Write-Host 'Diagnostic external connection blocked after successful control'
    $control=Start-Process python.exe -ArgumentList '-u','C:\ncb\fixture.py' -PassThru -RedirectStandardOutput C:\ncb\control.log
    try {
    $body = & $probe -fsS --max-time 5 --retry 3 --retry-connrefused --noproxy '*' http://127.0.0.1:18080/fixture
    if ($LASTEXITCODE -ne 0 -or ($body -join ' ') -notmatch 'NIVA-Fixture') {throw 'Local subscription unreachable'}
    $proxyBody = & $probe -fsS --max-time 5 --noproxy 'none.invalid' --proxy http://127.0.0.1:18081 http://niva.test:18082/proof
    if ($LASTEXITCODE -ne 0 -or $proxyBody -ne 'NIVA-LOOPBACK') {throw 'Local proxy unreachable'}
    Write-Host 'Diagnostic loopback control succeeded'
    } finally {
        if (!$control.HasExited) {Stop-Process -Id $control.Id -Force}
        $control.WaitForExit()
    }
    if (Test-Path C:\ncb\fixture.log) {throw 'Unexpected initial application receipts'}
    $fixture=Start-Process python.exe -ArgumentList '-u','C:\ncb\fixture.py' -PassThru -RedirectStandardOutput C:\ncb\fixture.log
    if ($job.previous) {
        $old=InstallClient 'C:\ncb\old.exe' $job.previous
        RunProof $old $true
        Stop-Process -Name 'clash-verge' -Force
        Start-Sleep 3
    }
    Write-Host ('Diagnostic installer length ' + (Get-Item C:\ncb\candidate.exe).Length)
    $app=InstallClient 'C:\ncb\candidate.exe' $job.input
    if (($app.VersionInfo.ProductVersion -split '\+')[0] -notin @($job.version,"$($job.version).0")) {throw 'Wrong application version'}
    $sign=(Get-AuthenticodeSignature C:\ncb\candidate.exe).Status.ToString()
    if ($sign -ne 'NotSigned') {throw 'Unexpected signature on independent unsigned build'}
    foreach ($entry in $job.installed.PSObject.Properties) {
        $path=Join-Path C:\NivaClient $entry.Name
        if ((Get-FileHash $path).Hash -ne $entry.Value) {throw 'Incorrect installed component'}
    }
    if (!(Get-Service clash_verge_service -ErrorAction SilentlyContinue)) {
        $p=Start-Process 'C:\NivaClient\resources\clash-verge-service-install.exe' -ArgumentList '--install-service' -Wait -PassThru
        if ($p.ExitCode -ne 0) {throw 'Service installation error'}
    }
    Start-Service clash_verge_service
    WaitUntil { (Get-Service clash_verge_service).Status -eq 'Running' }
    RunProof $app (!$job.previous)
    if (!(Select-String -Path .\fixture.log -Pattern 'SUBSCRIPTION OK' -Quiet)) {throw 'Import not observed'}
    $proofs=@(Select-String -Path .\fixture.log -Pattern 'PROXY GET /proof OK')
    if ($proofs.Count -lt (1+[int][bool]$job.previous)) {throw 'Missing proxy receipt'}
    @{ok=$true;version=$job.version;sha256=$job.input;arch='arm64';signature=$sign;service=$true;core=$true;imported=$true;proxy=$true;upgrade=[bool]$job.previous} | ConvertTo-Json -Compress | Set-Content -Encoding ascii C:\ncb\done.tmp
} catch {
    Write-Host ('Diagnostic type ' + $_.Exception.GetType().Name)
    Write-Host ('Diagnostic code ' + $_.Exception.HResult)
    foreach ($line in $_.ScriptStackTrace.Split("`n")) {
        if ($line -match 'line (\d+)$') { Write-Host ('Diagnostic stack line ' + $Matches[1]) }
    }
    if (Test-Path .\fixture.log) {
        Write-Host ('Diagnostic observed subscription ' + [bool](Select-String -Path .\fixture.log -Pattern 'SUBSCRIPTION OK' -Quiet))
        Write-Host ('Diagnostic observed connection ' + [bool](Select-String -Path .\fixture.log -Pattern 'PROXY GET /proof OK' -Quiet))
    }
    Write-Warning ('Stopped at line ' + $_.InvocationInfo.ScriptLineNumber)
    $_ | Out-File C:\ncb\runner.log -Append
    '{"ok":false}' | Set-Content -Encoding ascii C:\ncb\done.tmp
}
Move-Item C:\ncb\done.tmp C:\ncb\done.json
