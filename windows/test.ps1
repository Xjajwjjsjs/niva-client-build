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
    if ($Import) {
        Start-Process 'clash://install-config?name=NIVA-Fixture&url=http%3A%2F%2F127.0.0.1%3A18080%2Ffixture'
    }
    WaitUntil { Get-Process 'verge-mihomo' -ErrorAction SilentlyContinue }
    WaitUntil {
        $body = & curl.exe -fsS --max-time 4 --noproxy 'none.invalid' --proxy http://127.0.0.1:7897 http://niva.test:18082/proof 2>$null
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
    foreach ($file in $apps) {
        $rule = New-NetFirewallRule -DisplayName ('NIVA ephemeral ' + $file) -Direction Outbound -Action Block -Program $file -Profile Any -RemoteAddress '0.0.0.0-126.255.255.255','128.0.0.0-255.255.255.255','::/0'
        if ($rule.Enabled -ne 'True') {throw 'App network restriction unavailable'}
    }
    $fixture=Start-Process python.exe -ArgumentList '-u','C:\ncb\fixture.py' -PassThru -RedirectStandardOutput C:\ncb\fixture.log
    if ($job.previous) {
        $old=InstallClient 'C:\ncb\old.exe' $job.previous
        RunProof $old $true
        Stop-Process -Name 'clash-verge' -Force
        Start-Sleep 3
    }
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
    Write-Warning ('Stopped at line ' + $_.InvocationInfo.ScriptLineNumber)
    $_ | Out-File C:\ncb\runner.log -Append
    '{"ok":false}' | Set-Content -Encoding ascii C:\ncb\done.tmp
}
Move-Item C:\ncb\done.tmp C:\ncb\done.json
