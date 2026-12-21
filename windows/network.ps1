$ErrorActionPreference='Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted') {throw 'Wrong runner'}
New-Item -ItemType Directory -Path C:\ncb | Out-Null
Copy-Item "$PSScriptRoot\fixture.py" C:\ncb
Set-Location C:\ncb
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

$manifest=Get-Content "$PSScriptRoot\job.json" -Raw | ConvertFrom-Json
if ($manifest.approved) {throw 'This workflow only tests the fixture'}
if ($env:RUNNER_ARCH -eq 'ARM64') {
    $archive='mihomo-windows-arm64-v1.19.35.zip'
    $member='mihomo-windows-arm64.exe'
    $zipHash='1c97ca17a867bad9a5052cb3a3e2773c7ae6da814acb662c6047549ed7c243d2'
    $binHash='3e673a3fe151bc27648a04a48067512fc51cf2995703869d4d0ce4045b9a4d16'
} elseif ($env:RUNNER_ARCH -eq 'X64') {
    $archive='mihomo-windows-amd64-v2-v1.19.35.zip'
    $member='mihomo-windows-amd64-v2.exe'
    $zipHash='51fbb44fc87c9a2f0f39b2734525114599120e9b2a0c604b921dc26a1c041186'
    $binHash='ab30f18dbe4daa7923ce119287e6493c190a63eb18ca12ecbc00ab2549ae7a89'
} else {throw 'Unknown target'}
Invoke-WebRequest -Uri ("https://github.com/MetaCubeX/mihomo/releases/download/v1.19.35/"+$archive) -OutFile core.zip
if ((Get-FileHash core.zip).Hash -ne $zipHash) {throw 'Zip drift'}
Expand-Archive core.zip -DestinationPath C:\ncb\unpacked
New-Item -ItemType Directory C:\NivaClient | Out-Null
Copy-Item ("unpacked\"+$member) C:\NivaClient\verge-mihomo.exe
if ((Get-FileHash C:\NivaClient\verge-mihomo.exe).Hash -ne $binHash) {throw 'Binary drift'}
$server=Start-Process python.exe -ArgumentList '-u','C:\ncb\fixture.py' -PassThru -RedirectStandardOutput C:\ncb\fixture.log
$sub=& curl.exe -fsS --max-time 5 --retry 3 --retry-connrefused --noproxy '*' http://127.0.0.1:18080/fixture
if ($LASTEXITCODE -ne 0) {throw 'Synthetic subscription missing'}
"mixed-port: 7897" | Set-Content config.yaml -Encoding ascii
$sub | Add-Content config.yaml -Encoding ascii
$proc=Start-Process C:\NivaClient\verge-mihomo.exe -ArgumentList '-d','C:\ncb' -RedirectStandardOutput C:\ncb\core.log -PassThru
try {
    $body = & curl.exe -fsS --max-time 4 --retry 5 --retry-connrefused --noproxy 'none.invalid' --proxy http://127.0.0.1:7897 http://192.0.2.33:18082/proof
    if ($LASTEXITCODE -ne 0 -or $body -ne 'NIVA-LOOPBACK') {throw 'Actual core did not return the expected response'}
    if (!(Select-String -Path .\fixture.log -Pattern 'PROXY GET /proof OK' -Quiet)) {throw 'Missing tunnel proof'}
    Write-Host 'Diagnostic verified actual core and CONNECT tunnel'
} finally {
    if (!$proc.HasExited) {Stop-Process $proc.Id -Force}
    if (!$server.HasExited) {Stop-Process $server.Id -Force}
}
