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
