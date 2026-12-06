#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
Installs the hub as a service on this machine, checks it, upgrades it, then removes it. The last install of the first
pass comes from the release package (build-package.ps1), the others from the source checkout. A second pass does it
in folders of your choice. CI runs it on a disposable runner; do not run it on a machine that already has a
svcmon-hub service or data.

    .\smoke-test.ps1 [-JarPath path-to-jar]
#>
[CmdletBinding()]
param([string]$JarPath)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Name = 'svcmon-hub'
$Port = 18080
$Url = "http://127.0.0.1:$Port"
$InstallDir = Join-Path $env:ProgramFiles $Name
$DataDir = Join-Path $env:ProgramData $Name
$StandardInstallDir = $InstallDir
$StandardDataDir = $DataDir
# The second pass: one folder of your choice for everything, a level below a folder the installer makes.
$CustomRoot = Join-Path $env:SystemDrive 'svcmon-smoke-test'
$CustomDataDir = Join-Path $CustomRoot 'hub'
$CustomInstallDir = Join-Path $CustomDataDir 'app'
$install = Join-Path $PSScriptRoot 'install.ps1'
$uninstall = Join-Path $PSScriptRoot 'uninstall.ps1'
$buildPackage = Join-Path $PSScriptRoot 'build-package.ps1'
$pkgDir = $null
$jarArgs = @{}
if ($JarPath) { $jarArgs.JarPath = $JarPath }

function Check([string]$What, [scriptblock]$Test) {
    if (-not (& $Test)) { throw "FAIL: $What" }
    Write-Host "ok: $What"
}
function Healthy { try { Invoke-RestMethod "$Url/api/v1/health" -TimeoutSec 3 | Out-Null; $true } catch { $false } }
function TokenWorks([string]$t) {
    try { Invoke-RestMethod "$Url/api/v1/hub" -Headers @{ Authorization = "Bearer $t" } -TimeoutSec 3 | Out-Null; $true } catch { $false }
}
# Wide, because Out-String wraps Write-Host lines at the console width (120 on the runner), which would split a
# long plan line in the middle of the folder a check looks for.
function Capture([scriptblock]$Run) { (& $Run *>&1 | Out-String -Width 4096) }
# The folders in the plan and the uninstall come from what Windows recorded, so compare them ignoring case.
function HasText([string]$In, [string]$Text) { $In.IndexOf($Text, [StringComparison]::OrdinalIgnoreCase) -ge 0 }
function StandardUntouched { -not ((Test-Path $StandardInstallDir) -or (Test-Path $StandardDataDir)) }
function ServiceProgramDir { Split-Path -Parent ((Get-CimInstance Win32_Service -Filter "Name='$Name'").PathName.Trim().Trim('"')) }

if (Get-Service -Name $Name -ErrorAction SilentlyContinue) { throw "$Name is already installed here; refusing to touch it" }
if (Test-Path $CustomRoot) { throw "$CustomRoot exists already; refusing to touch it" }

try {
    Write-Host '== fresh install'
    $out = Capture { & $install @jarArgs -Port $Port }
    Write-Host $out
    $token = [regex]::Match($out, 'svm_a_[0-9a-f]{64}').Value
    Check 'install printed an admin token' { $token }
    $svc = Get-CimInstance Win32_Service -Filter "Name='$Name'"
    Check 'service is running' { $svc.State -eq 'Running' }
    Check 'service starts at boot' { $svc.StartMode -eq 'Auto' }
    Check 'runs as its own virtual account, not SYSTEM' { $svc.StartName -eq "NT SERVICE\$Name" }
    Check 'health answers on the chosen port' { Healthy }
    Check 'the printed token is accepted' { TokenWorks $token }
    Check 'the token is not left in the settings file' { -not (Select-String -Path "$DataDir\application.yml" -Pattern 'bootstrap-admin-token' -Quiet) }
    Check 'database is in the data folder' { Test-Path "$DataDir\data\svcmon.db" }
    Check 'the hub wrote a log' { @(Get-ChildItem "$DataDir\logs" -Filter '*.log').Count -gt 0 }
    Check 'the token is not in the logs' { -not (Select-String -Path "$DataDir\logs\*" -Pattern $token -Quiet) }
    Check 'ordinary users cannot read the settings' {
        -not ((Get-Acl "$DataDir\application.yml").Access | Where-Object { $_.IdentityReference.Value -match 'Users|Everyone' })
    }

    Write-Host '== a dry run now plans an upgrade and changes nothing'
    $plan = Capture { & $install @jarArgs -DryRun }
    Check 'the plan says upgrade' { $plan -match 'Mode\s+upgrade' }
    Check 'the plan keeps the port from the settings file' { $plan -match "Port\s+$Port \(kept from" }
    Check 'the service is still running' { (Get-Service -Name $Name).Status -eq 'Running' }

    Write-Host '== upgrade (run again)'
    $out = Capture { & $install @jarArgs }
    Write-Host $out
    Check 'upgrade keeps the old port from the settings file' { Healthy }
    Check 'upgrade keeps the admin token valid' { TokenWorks $token }
    Check 'upgrade prints no second token' { $out -notmatch 'svm_a_' }

    Write-Host '== change the port'
    $oldUrl = $Url
    $Port = 18081
    $Url = "http://127.0.0.1:$Port"
    Write-Host (Capture { & $install @jarArgs -Port $Port })
    Check 'health answers on the new port' { Healthy }
    Check 'the old port is closed' { try { Invoke-RestMethod "$oldUrl/api/v1/health" -TimeoutSec 3 | Out-Null; $false } catch { $true } }
    Check 'the settings file has the new port' { Select-String -Path "$DataDir\application.yml" -Pattern '^  port: 18081$' -Quiet }
    Check 'the admin token is still valid on the new port' { TokenWorks $token }

    Write-Host '== restart'
    Restart-Service -Name $Name
    for ($i = 0; $i -lt 60 -and -not (Healthy); $i++) { Start-Sleep -Seconds 1 }
    Check 'healthy after a restart' { Healthy }
    Check 'token still valid after a restart' { TokenWorks $token }

    Write-Host '== uninstall, keeping data'
    & $uninstall
    Check 'service is gone' { -not (Get-Service -Name $Name -ErrorAction SilentlyContinue) }
    Check 'program folder is gone' { -not (Test-Path $InstallDir) }
    Check 'the hub no longer answers' { -not (Healthy) }
    Check 'settings are kept' { Test-Path "$DataDir\application.yml" }
    Check 'database is kept' { Test-Path "$DataDir\data\svcmon.db" }

    # Everything above installed from the source checkout, which downloads WinSW. The release package is the route
    # most people take: build it, unpack it and install from there, where the jar and WinSW sit beside install.ps1.
    Write-Host '== reinstall over kept data from the release package, then purge'
    $pkgDir = Join-Path ([System.IO.Path]::GetTempPath()) ('svcmon-pkg-' + [guid]::NewGuid().ToString('N'))
    & $buildPackage @jarArgs -OutDir $pkgDir
    $zip = @(Get-ChildItem -LiteralPath $pkgDir -Filter '*.zip')
    Check 'the package was built' { $zip.Count -eq 1 }
    Expand-Archive -LiteralPath $zip[0].FullName -DestinationPath (Join-Path $pkgDir 'unpacked')
    $pkgRoot = (Get-ChildItem -LiteralPath (Join-Path $pkgDir 'unpacked') -Directory)[0].FullName
    $pkgInstall = Join-Path $pkgRoot 'install.ps1'
    $plan = Capture { & $pkgInstall -DryRun }
    Check 'the plan reinstalls over the kept data' { $plan -match 'Mode\s+reinstall' }
    Check 'the plan takes the jar and WinSW from the package, with no download' { ($plan -match 'beside this script') -and ($plan -notmatch 'download WinSW') }
    $out = Capture { & $pkgInstall }
    Write-Host $out
    Check 'the packaged install does not download WinSW' { $out -notmatch 'Downloading' }
    Check 'reinstall prints no new token' { $out -notmatch 'svm_a_' }
    Check 'reinstall keeps the old token valid' { TokenWorks $token }
    Check 'the service wrapper is the packaged WinSW' {
        (Get-FileHash "$InstallDir\$Name.exe" -Algorithm SHA256).Hash -eq (Get-FileHash (Join-Path $pkgRoot 'WinSW-x64.exe') -Algorithm SHA256).Hash
    }
    & $uninstall -Purge
    Check 'data folder is deleted' { -not (Test-Path $DataDir) }
    Check 'service is gone' { -not (Get-Service -Name $Name -ErrorAction SilentlyContinue) }

    Write-Host '== folders of your choice: install'
    $InstallDir = $CustomInstallDir
    $DataDir = $CustomDataDir
    $folders = @{ InstallDir = $CustomInstallDir; DataDir = $CustomDataDir }
    $Port = 18082
    $Url = "http://127.0.0.1:$Port"
    $out = Capture { & $install @jarArgs @folders -Port $Port }
    Write-Host $out
    $token = [regex]::Match($out, 'svm_a_[0-9a-f]{64}').Value
    Check 'install printed an admin token' { $token }
    Check 'health answers' { Healthy }
    Check 'the printed token is accepted' { TokenWorks $token }
    Check 'the service runs the wrapper in the chosen program folder' { (ServiceProgramDir) -eq $CustomInstallDir }
    Check 'the jar is in the chosen program folder' { Test-Path "$CustomInstallDir\$Name.jar" }
    Check 'the settings and database are in the chosen data folder' { (Test-Path "$CustomDataDir\application.yml") -and (Test-Path "$CustomDataDir\data\svcmon.db") }
    Check 'nothing went to the standard folders' { StandardUntouched }

    Write-Host '== folders of your choice: a dry run without the folder options finds them'
    $plan = Capture { & $install @jarArgs -DryRun }
    Check 'the plan says upgrade' { $plan -match 'Mode\s+upgrade' }
    Check 'with the program folder of the installed service' { (HasText $plan "-> $CustomInstallDir\$Name.jar (from the installed service)") }
    Check 'and its data folder' { (HasText $plan "Data     $CustomDataDir (settings, database, logs) (from the installed service)") }
    Check 'and the port from its settings file' { $plan -match "Port\s+$Port \(kept from" }

    Write-Host '== folders of your choice: another folder is refused'
    $out = Capture { & $install @jarArgs -InstallDir $StandardInstallDir }
    Check 'another program folder fails' { $LASTEXITCODE -eq 1 }
    Check 'because the installer does not move an install' { $out -match 'does not move an install' }
    $out = Capture { & $install @jarArgs -DataDir $StandardDataDir }
    Check 'so does another data folder' { ($LASTEXITCODE -eq 1) -and ($out -match "installed with its data folder in $([regex]::Escape($CustomDataDir))") }
    Check 'the same folders, written differently, are accepted' {
        $p = Capture { & $install @jarArgs -DryRun -InstallDir ($CustomInstallDir.ToUpperInvariant() + '\') -DataDir ($CustomDataDir + '\') }
        ($LASTEXITCODE -eq 0) -and (HasText $p "-> $CustomInstallDir\$Name.jar (-InstallDir)")
    }
    Check 'the service is still healthy' { Healthy }
    Check 'and the standard folders untouched' { StandardUntouched }

    Write-Host '== folders of your choice: upgrade without the folder options'
    $out = Capture { & $install @jarArgs }
    Write-Host $out
    Check 'the upgrade keeps the token valid' { TokenWorks $token }
    Check 'and prints no second token' { $out -notmatch 'svm_a_' }
    Check 'the service still runs from the chosen program folder' { (ServiceProgramDir) -eq $CustomInstallDir }
    Check 'the database is where it was' { Test-Path "$CustomDataDir\data\svcmon.db" }
    Check 'and nothing went to the standard folders' { StandardUntouched }

    Write-Host '== folders of your choice: uninstall, then purge'
    $out = Capture { & $uninstall }
    Write-Host $out
    Check 'service is gone' { -not (Get-Service -Name $Name -ErrorAction SilentlyContinue) }
    Check 'the program folder is gone' { -not (Test-Path $CustomInstallDir) }
    Check 'the settings and database are kept' { (Test-Path "$CustomDataDir\application.yml") -and (Test-Path "$CustomDataDir\data\svcmon.db") }
    Check 'the uninstall prints the folders to name again' { (HasText $out "-InstallDir '$CustomInstallDir' -DataDir '$CustomDataDir'") }
    $out = Capture { & $uninstall -Purge }
    Check 'a purge without the folders deletes nothing here' { Test-Path "$CustomDataDir\data\svcmon.db" }
    Check 'and says so' { $out -match 'Found no settings, database or logs' }
    & $uninstall -Purge @folders
    Check 'a purge with the folders deletes the data folder' { -not (Test-Path $CustomDataDir) }
    Check 'but not the folder above it' { Test-Path $CustomRoot }
    Check 'and nothing went to the standard folders' { StandardUntouched }
    Remove-Item -LiteralPath $CustomRoot -Force

    Write-Host 'All checks passed.'
} catch {
    Write-Host $_
    if (Test-Path "$DataDir\logs") {
        Get-ChildItem "$DataDir\logs" | ForEach-Object { Write-Host "--- $($_.Name)"; Get-Content $_.FullName -Tail 40 }
    }
    throw
} finally {
    if ($pkgDir -and (Test-Path -LiteralPath $pkgDir)) { Remove-Item -LiteralPath $pkgDir -Recurse -Force -ErrorAction SilentlyContinue }
}
