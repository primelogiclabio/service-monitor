#Requires -Version 5.1
<#
.SYNOPSIS
Installs the Service Monitor hub as a Windows service with WinSW. Safe to run again to upgrade.

.DESCRIPTION
Layout: program in $InstallDir (svcmon-hub.exe is the WinSW wrapper, with svcmon-hub.xml and the jar);
settings, database and logs in $DataDir. The service runs as the virtual account NT SERVICE\svcmon-hub and
starts at boot. An existing application.yml and database are never touched, except for its port line when you
pass -Port. Nothing is written to the registry except the service entry that Windows itself creates for every
service. Installing needs an elevated PowerShell; -DryRun does not, except that a dry run of an upgrade needs
one, or -DataDir, to find the data folder. An upgrade finds both folders from the installed service, so
-InstallDir and -DataDir can be left out then.

.PARAMETER JarPath
The hub jar. Default: the svcmon-hub-*.jar beside this script (the release package), else hub\target\svcmon-hub-*.jar
in this repository.

.PARAMETER JavaPath
java.exe of a Java 21 or newer. Default: JAVA_HOME, then PATH.

.PARAMETER Port
HTTP port (default 8080 for a new install). On an existing install it changes server.port in application.yml;
without -Port the port already in that file is kept.

.PARAMETER InstallDir
The program folder: svcmon-hub.exe (the WinSW wrapper), svcmon-hub.xml and the jar. Default for a new install:
svcmon-hub under Program Files. An upgrade reads it from the installed service. This installer does not move an
install, so a folder that differs from the installed one is refused.

.PARAMETER DataDir
The folder for the settings (application.yml), the database (data) and the logs (logs). Default for a new install:
svcmon-hub under ProgramData. An upgrade reads it from the installed service's svcmon-hub.xml, which only an
elevated PowerShell can read; a folder that differs from the installed one is refused.

.PARAMETER WinSWPath
A copy of the pinned WinSW release to use. It must match the pinned SHA-256. Without it the installer uses
WinSW-x64.exe beside this script (the release package has one), and only when there is none downloads the pinned
release. A copy that does not match the pinned SHA-256 is an error; it is never replaced by a download.

.PARAMETER DryRun
Print what the install would do and change nothing. In an elevated console it then asks whether to go ahead
(answer y or n, or type a different port number); otherwise it only prints the plan.
#>
[CmdletBinding()]
param(
    [string]$JarPath,
    [string]$JavaPath,
    [ValidateRange(1, 65535)][int]$Port = 8080,
    [string]$InstallDir,
    [string]$DataDir,
    [string]$WinSWPath,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$ServiceName = 'svcmon-hub'
# WinSW 2.x, the self-contained x64 build (no .NET Framework needed; 64-bit Windows on ARM runs it emulated).
$WinSWVersion = 'v2.12.0'
$WinSWAsset = 'WinSW-x64.exe'
$WinSWSha256 = '05B82D46AD331CC16BDC00DE5C6332C1EF818DF8CEEFCD49C726553209B3A0DA'
$WinSWUrl = "https://github.com/winsw/winsw/releases/download/$WinSWVersion/$WinSWAsset"

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Find-Jar {
    if ($JarPath) {
        if (-not (Test-Path -LiteralPath $JarPath -PathType Leaf)) { throw "Jar not found: $JarPath" }
        return (Resolve-Path -LiteralPath $JarPath).Path
    }
    # Beside this script is the release package; hub\target is a source checkout.
    foreach ($dir in @($PSScriptRoot, (Join-Path $PSScriptRoot '..\..\target'))) {
        $found = @(Get-ChildItem -Path $dir -Filter 'svcmon-hub-*.jar' -ErrorAction SilentlyContinue)
        if ($found.Count -gt 1) { throw "More than one jar in $dir. Pick one with -JarPath." }
        if ($found.Count -eq 1) { return $found[0].FullName }
    }
    throw 'No jar found. Build it (cd hub; mvn -DskipTests package) or pass -JarPath.'
}

function Find-Java {
    $java = $JavaPath
    if (-not $java -and $env:JAVA_HOME) { $java = Join-Path $env:JAVA_HOME 'bin\java.exe' }
    if (-not $java) {
        $cmd = Get-Command java.exe -ErrorAction SilentlyContinue
        if ($cmd) { $java = $cmd.Source }
    }
    if (-not $java -or -not (Test-Path -LiteralPath $java -PathType Leaf)) {
        throw 'java.exe not found. Install Java 21 or newer, or pass -JavaPath.'
    }
    $java = (Resolve-Path -LiteralPath $java).Path
    # java -version writes to stderr, so read it from a process of our own instead of the pipeline.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $java
    $psi.Arguments = '-version'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $text = $proc.StandardError.ReadToEnd() + $proc.StandardOutput.ReadToEnd()
    $proc.WaitForExit()
    if ($text -notmatch 'version "(\d+)' -or [int]$Matches[1] -lt 21) { throw "$java is not Java 21 or newer." }
    $script:JavaMajor = [int]$Matches[1]
    return $java
}

function Assert-WinSWHash {
    param([string]$File, [string]$Origin)
    $actual = (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash
    if ($actual -ne $WinSWSha256) {
        throw "$Origin ($File) does not match the pinned SHA-256 of $WinSWAsset $WinSWVersion (expected $WinSWSha256, got $actual); not installing it."
    }
}

# Decides where WinSW comes from and sets WinSWSource ('param', 'beside' or 'download') and WinSWFile, in this order:
# -WinSWPath, then WinSW-x64.exe beside this script (the release package ships one), then a download, which is
# what running from a source checkout does. A file that is found but is not the pinned release is an error: it is
# never swapped for a download, so a wrong or tampered copy cannot go unnoticed.
function Resolve-WinSW {
    $script:WinSWFile = $null
    if ($WinSWPath) {
        if (-not (Test-Path -LiteralPath $WinSWPath -PathType Leaf)) { throw "WinSW file not found: $WinSWPath" }
        $script:WinSWSource = 'param'
        $script:WinSWFile = (Resolve-Path -LiteralPath $WinSWPath).Path
        $script:WinSWOrigin = 'The -WinSWPath file'
    } elseif (Test-Path -LiteralPath (Join-Path $PSScriptRoot $WinSWAsset) -PathType Leaf) {
        $script:WinSWSource = 'beside'
        $script:WinSWFile = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot $WinSWAsset)).Path
        $script:WinSWOrigin = "The $WinSWAsset beside this script"
    } else {
        $script:WinSWSource = 'download'
        $script:WinSWOrigin = 'The downloaded file'
        return
    }
    Assert-WinSWHash $script:WinSWFile $script:WinSWOrigin
}

# Puts the checked WinSW at $Target. A local copy is checked again here, in case it changed since the plan.
function Get-WinSW {
    param([string]$Target)
    $source = $script:WinSWFile
    $temp = $null
    if ($script:WinSWSource -eq 'download') {
        $temp = Join-Path ([System.IO.Path]::GetTempPath()) ("winsw-" + [guid]::NewGuid().ToString('N') + '.exe')
        Write-Host "Downloading $WinSWAsset $WinSWVersion from github.com/winsw/winsw ..."
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $WinSWUrl -OutFile $temp -UseBasicParsing
        $source = $temp
    }
    try {
        Assert-WinSWHash $source $script:WinSWOrigin
        Copy-Item -LiteralPath $source -Destination $Target -Force
    } finally {
        if ($temp -and (Test-Path -LiteralPath $temp)) { Remove-Item -LiteralPath $temp -Force }
    }
}

function Wait-ServiceGone {
    for ($i = 0; $i -lt 30; $i++) {
        if (-not (Get-Service -Name $ServiceName -ErrorAction SilentlyContinue)) { return }
        Start-Sleep -Seconds 1
    }
    throw "Service $ServiceName is still registered (marked for deletion?). Close Services and other tools that have it open, then run this again."
}

function Lock-Folder {
    param([string]$Path, [string]$ServiceRights)
    # SIDs, not names, so this works on any Windows language: S-1-5-18 is SYSTEM, S-1-5-32-544 is Administrators.
    & icacls.exe $Path /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "NT SERVICE\${ServiceName}:(OI)(CI)$ServiceRights" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls failed on $Path (exit $LASTEXITCODE)." }
}

function YamlQuote([string]$s) { "'" + $s.Replace("'", "''") + "'" }

# ---- 1. Look at the machine and the inputs. Nothing here changes anything. ----

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$portGiven = $PSBoundParameters.ContainsKey('Port')
$problems = @()
$existing = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue

# The two folders: the option, else the installed service's, else the default. Once the service is installed
# there is no default to fall back on: the install locks the folders it uses, so it must not guess one.
function Get-FullDir([string]$Dir) {
    $full = [System.IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($Dir.Trim()))
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }   # but C:\ stays C:\
    return $full
}
function Test-SameDir([string]$A, [string]$B) { [string]::Equals($A, $B, [StringComparison]::OrdinalIgnoreCase) }
# Sets the variable named $Var to the folder (option -$Param, else $Found from the installed service, else
# $Default) and ${Var}Source to where it came from, for the plan. A missing installed folder is a problem.
function Select-Dir([string]$Var, [string]$Param, [string]$Found, [string]$Default, [string]$What, [string]$NotFound) {
    if ($script:BoundDirs.ContainsKey($Param)) {
        $dir = Get-FullDir $script:BoundDirs[$Param]
        $source = "-$Param"
        if ($Found -and -not (Test-SameDir $dir $Found)) {
            $script:problems += "the hub is installed with its $What folder in $Found, not $dir. This installer does not move an install: run uninstall.ps1 (it keeps the settings and data), move the folders yourself, then install with the new ones"
        } elseif ($Found) {
            $dir = $Found
        }
    } elseif ($Found) {
        $dir = $Found
        $source = 'from the installed service'
    } else {
        if ($existing) { $script:problems += $NotFound }
        $dir = $Default
        $source = 'default'
    }
    Set-Variable -Scope Script -Name $Var -Value $dir
    Set-Variable -Scope Script -Name "${Var}Source" -Value $source
}
$script:BoundDirs = @{}
foreach ($p in 'InstallDir', 'DataDir') {
    if ($PSBoundParameters.ContainsKey($p)) {
        if (-not $PSBoundParameters[$p].Trim()) { $problems += "-$p needs a folder" } else { $script:BoundDirs[$p] = $PSBoundParameters[$p] }
    }
}

# The program folder is the one of the wrapper the service runs. WinSW registers its full path, quoted:
# "C:\Program Files\svcmon-hub\svcmon-hub.exe".
$foundInstall = $null
$servicePath = ''
if ($existing) {
    $svc = Get-CimInstance -ClassName Win32_Service -Filter "Name='$ServiceName'" -ErrorAction SilentlyContinue
    if ($svc -and $svc.PathName) {
        $servicePath = $svc.PathName.Trim()
        $exe = if ($servicePath -match '^"([^"]+)"') { $Matches[1] } else { $servicePath }
        if ([System.IO.Path]::IsPathRooted($exe) -and (Split-Path -Leaf $exe) -eq "$ServiceName.exe") {
            $foundInstall = Get-FullDir (Split-Path -Parent $exe)
        }
    }
}
Select-Dir InstallDir InstallDir $foundInstall (Join-Path $env:ProgramFiles $ServiceName) program `
    "cannot find the program folder of the installed $ServiceName service (it runs $servicePath): name it with -InstallDir"

# The data folder is the service's working directory, in the svcmon-hub.xml beside the wrapper. The program folder
# is locked to SYSTEM, Administrators and the service, so only an elevated PowerShell can read it.
$foundData = $null
$xmlNotFound = $null
$xmlUnreadable = $null
if ($existing -and -not $foundInstall -and -not $script:BoundDirs.ContainsKey('InstallDir')) {
    $xmlNotFound = "cannot find the data folder of the installed $ServiceName service without its program folder: name it with -DataDir"
} elseif ($existing) {
    $xmlFile = Join-Path $(if ($foundInstall) { $foundInstall } else { $InstallDir }) "$ServiceName.xml"
    try {
        $wd = ([xml][System.IO.File]::ReadAllText($xmlFile)).service.workingdirectory
        if ($wd -is [string] -and $wd.Trim() -and [System.IO.Path]::IsPathRooted([Environment]::ExpandEnvironmentVariables($wd.Trim()))) {
            $foundData = Get-FullDir $wd
        } else {
            $xmlNotFound = "cannot find the data folder in $xmlFile (its workingdirectory): name it with -DataDir"
        }
    } catch {
        $e = $_.Exception
        if ($e.InnerException) { $e = $e.InnerException }   # .NET errors come wrapped in a MethodInvocationException
        if ($e -is [System.UnauthorizedAccessException] -and -not $isAdmin) { $xmlUnreadable = $xmlFile }
        $xmlNotFound = if ($xmlUnreadable) {
            "the data folder is named in $xmlFile, which only an elevated PowerShell can read: run this elevated, or name it with -DataDir"
        } else {
            "cannot read the data folder from $xmlFile ($($e.Message)): name it with -DataDir"
        }
    }
}
Select-Dir DataDir DataDir $foundData (Join-Path $env:ProgramData $ServiceName) data $xmlNotFound

$wrapper = Join-Path $InstallDir "$ServiceName.exe"
$conf = Join-Path $DataDir 'application.yml'
$db = Join-Path $DataDir 'data\svcmon.db'
$confExists = Test-Path -LiteralPath $conf
$dbExists = Test-Path -LiteralPath $db
$confPort = $null
if ($confExists) {
    try {
        $m = [regex]::Match((Get-Content -LiteralPath $conf -Raw -Encoding UTF8), '(?m)^(?:  port|server\.port):\s*(\d+)')
        if ($m.Success) { $confPort = [int]$m.Groups[1].Value }
    } catch { }   # a dry run without rights to the file cannot see the port in it
}

# Sets PlanPort and PlanPortNote: -Port, else the port in the settings file, else 8080.
function Resolve-Port {
    if ($portGiven) {
        $script:PlanPort = $Port
        $script:PlanPortNote = if ($confExists -and $Port -ne $confPort) { '-Port; changes the port in the settings file' } else { '-Port' }
    } elseif ($confExists) {
        $script:PlanPort = if ($confPort) { $confPort } else { 8080 }
        $script:PlanPortNote = "kept from $conf"
    } else {
        $script:PlanPort = 8080
        $script:PlanPortNote = 'default; change it with -Port'
    }
}

# Returns what holds TCP port $p, or $null when it is free. The hub's own running service does not count on its
# own port: it is stopped before the new one starts. Binding is the test, because that is what the hub will do
# (and it also catches the port ranges Windows reserves), then the owner is looked up for the message.
function Get-PortOwner([int]$p) {
    if ($existing -and $existing.Status -eq 'Running' -and $confPort -eq $p) { return $null }
    # Windows lets a wildcard bind succeed next to a listener on one address, so look at the listeners first.
    try {
        $c = Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction Stop | Select-Object -First 1
        $proc = Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue
        if ($proc) { return "$($proc.ProcessName) (pid $($c.OwningProcess))" }
        return 'another program'
    } catch { }   # nothing listening (the cmdlet errors when it finds none), or the cmdlet is missing
    try {
        $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $p)
        $listener.ExclusiveAddressUse = $true
        $listener.Start()
        $listener.Stop()
        return $null
    } catch {
        return 'another program, or a port range Windows has reserved'
    }
}

if (-not $isAdmin -and -not $DryRun) { $problems += 'run this from an elevated PowerShell (Run as administrator); -DryRun works without' }
$jar = $null
$java = $null
$script:JavaMajor = $null
$script:WinSWSource = $null
$script:WinSWFile = $null
$script:WinSWOrigin = $null
try { $jar = Find-Jar } catch { $problems += $_.Exception.Message }
try { $java = Find-Java } catch { $problems += $_.Exception.Message }
try { Resolve-WinSW } catch { $problems += $_.Exception.Message }
Resolve-Port
$script:Busy = Get-PortOwner $script:PlanPort
# A dry run shows a busy port in the plan instead, so you can pick another at the prompt.
if ($script:Busy -and -not $DryRun) { $problems += "port $($script:PlanPort) is already in use by $($script:Busy); choose another with -Port" }
if ($problems.Count -gt 0) {
    Write-Host 'Cannot install yet:'
    $problems | ForEach-Object { Write-Host "  - $_" }
    exit 1
}

# ---- 2. The plan ----

function SourceNote([string]$Source) { if ($Source -ne 'default') { " ($Source)" } }

function Show-Plan {
    if ($existing) { $mode = 'upgrade: the service is installed; its settings and data are kept' }
    elseif ($confExists -or $dbExists) { $mode = 'reinstall over settings and data left by an earlier install' }
    else { $mode = 'new install' }
    Resolve-Port
    $effective = $script:PlanPort
    $note = $script:PlanPortNote
    $script:Busy = Get-PortOwner $effective
    $status = if ($script:Busy) { "IN USE by $($script:Busy)" } else { 'free' }
    $script:n = 0
    function Step([string]$text) { $script:n++; Write-Host ("    {0}. {1}" -f $script:n, $text) }
    Write-Host 'Install plan (nothing has been changed yet)'
    Write-Host ("  {0,-8} {1}" -f 'Mode', $mode)
    Write-Host ("  {0,-8} {1}" -f 'Jar', "$jar -> $(Join-Path $InstallDir "$ServiceName.jar")$(SourceNote $script:InstallDirSource)")
    Write-Host ("  {0,-8} {1}" -f 'Data', "$DataDir (settings, database, logs)$(SourceNote $script:DataDirSource)")
    Write-Host ("  {0,-8} {1}" -f 'Java', "$java (version $script:JavaMajor)")
    Write-Host ("  {0,-8} {1}" -f 'Port', "$effective ($note) - $status")
    Write-Host ("  {0,-8} {1}" -f 'URL', "http://localhost:$effective")
    Write-Host '  Steps:'
    if ($existing) { Step "stop the running $ServiceName service and remove its registration (files and data stay)" }
    switch ($script:WinSWSource) {
        'param' { Step "copy WinSW $WinSWVersion from -WinSWPath ($script:WinSWFile; matches the pinned SHA-256) to $wrapper" }
        'beside' { Step "copy WinSW $WinSWVersion from the copy beside this script ($script:WinSWFile; matches the pinned SHA-256) to $wrapper; nothing is downloaded" }
        default { Step "download $WinSWAsset $WinSWVersion (about 18 MB) from github.com/winsw/winsw, check it matches the pinned SHA-256 and save it as $wrapper (no -WinSWPath, and no $WinSWAsset beside this script)" }
    }
    Step "create $InstallDir (program) and $DataDir (settings, data, logs), and copy the jar into the first"
    if (-not $confExists) { Step "write $conf with port $effective and the data folder $(Join-Path $DataDir 'data')" }
    elseif ($effective -ne $confPort) { Step "keep $conf, changing only its port line to $effective" }
    else { Step "keep $conf as it is" }
    Step "write $(Join-Path $InstallDir "$ServiceName.xml") and register the service $ServiceName with WinSW (starts at boot, restarts after a crash, runs $java)"
    Step "run it as the virtual account NT SERVICE\$ServiceName (no password) and lock both folders to SYSTEM, Administrators and that account"
    Step "start the service and wait up to 60 s for http://127.0.0.1:$effective/api/v1/health"
    if ($dbExists) { Step 'keep the existing database and its admin token' }
    elseif (-not $confExists) { Step 'make an admin token for the new database: put it in the new settings file for the first start, check it works, print it once, remove it from the file' }
    else { Step 'no admin token is made here (existing settings file); the hub prints one to its log on first start' }
    Write-Host "  Registry: only the service entry HKLM\SYSTEM\CurrentControlSet\Services\$ServiceName that Windows creates for every service."
    Write-Host "  Not touched: the firewall (open port $effective yourself if agents connect from other machines), other services."
    if (-not $isAdmin) { Write-Host '  A real install needs an elevated PowerShell (Run as administrator).' }
    if ($xmlUnreadable) { Write-Host "  Not checked: that -DataDir is the installed service's data folder, which is named in $xmlUnreadable; only an elevated PowerShell can read it, and the real install refuses another folder." }
    if ($script:Busy) { Write-Host "  Blocked: port $effective is in use by $($script:Busy), so the install would stop. Choose another with -Port." }
}

if ($DryRun) {
    Show-Plan
    $canAsk = $isAdmin -and [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected
    if (-not $canAsk) {
        Write-Host ''
        if ($script:Busy) {
            Write-Host 'Dry run only. The port is taken: choose another with -Port before installing.'
            exit 1
        }
        Write-Host 'Dry run only. Run again without -DryRun (elevated) to install.'
        exit 0
    }
    while ($true) {
        Write-Host ''
        $answer = (Read-Host 'Proceed with the real installation? [y/N], or type a port number to change it').Trim()
        if ($answer -match '^(y|yes)$') {
            if ($script:Busy) {
                Write-Host "Port $($script:PlanPort) is in use by $($script:Busy). Type another port number, or n to cancel."
                continue
            }
            break
        }
        if ($answer -eq '' -or $answer -match '^(n|no)$') { Write-Host 'Cancelled; nothing was changed.'; exit 0 }
        if ($answer -match '^\d+$' -and [int]$answer -ge 1 -and [int]$answer -le 65535) {
            $Port = [int]$answer
            $portGiven = $true
            Write-Host ''
            Show-Plan
        } else {
            Write-Host 'Please answer y, n, or a port number from 1 to 65535.'
        }
    }
    Write-Host ''
}

# ---- 3. The install. Everything below changes the machine. ----

# An older install: stop it and remove its registration; files and data stay.
if ($existing) {
    Write-Host "Stopping the existing $ServiceName service for the upgrade ..."
    if ($existing.Status -ne 'Stopped') { Stop-Service -Name $ServiceName -Force; $existing.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(60)) }
    if (Test-Path -LiteralPath $wrapper) { & $wrapper uninstall | Out-Null } else { & sc.exe delete $ServiceName | Out-Null }
    Wait-ServiceGone
}

New-Item -ItemType Directory -Force -Path $InstallDir, $DataDir, (Join-Path $DataDir 'data'), (Join-Path $DataDir 'logs') | Out-Null
Get-WinSW -Target $wrapper
Copy-Item -LiteralPath $jar -Destination (Join-Path $InstallDir "$ServiceName.jar") -Force

# Settings. A new database gets an admin token of ours in the new file for the first start only; we check it
# works, show it once and take it out again. A settings file that already exists is only ever edited for
# -Port, and only its port line.
$token = $null
if (Test-Path -LiteralPath $conf) {
    Write-Host "Kept existing $conf"
    $text = Get-Content -LiteralPath $conf -Raw -Encoding UTF8
    $m = [regex]::Match($text, '(?m)^(?:  port|server\.port):\s*(\d+)')
    if (-not $portGiven) {
        $Port = if ($m.Success) { [int]$m.Groups[1].Value } else { 8080 }
    } elseif (-not $m.Success -or [int]$m.Groups[1].Value -ne $Port) {
        $one = 1
        if ($m.Success) {
            $text = ([regex]'(?m)^(  port|server\.port):[ \t]*\d+').Replace($text, "`${1}: $Port", $one)
        } elseif ($text -match '(?m)^server:[ \t]*\r?$') {
            $text = ([regex]'(?m)^server:[ \t]*\r?$').Replace($text, "server:`r`n  port: $Port", $one)
        } else {
            $text = $text.TrimEnd() + "`r`nserver:`r`n  port: $Port`r`n"
        }
        [System.IO.File]::WriteAllText($conf, $text, $Utf8NoBom)
        Write-Host "Set the port to $Port in $conf"
    }
} else {
    $lines = @(
        "# Service Monitor hub settings. Every key in the README's configuration table can be set here;",
        "# restart the service after editing (Restart-Service $ServiceName).",
        'server:',
        "  port: $Port",
        'svcmon:',
        "  data-dir: $(YamlQuote (Join-Path $DataDir 'data'))"
    )
    if (-not (Test-Path -LiteralPath $db)) {
        $bytes = New-Object byte[] 32
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        $rng.GetBytes($bytes)
        $rng.Dispose()
        $token = 'svm_a_' + (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
        $lines += "  bootstrap-admin-token: $token"
    }
    [System.IO.File]::WriteAllText($conf, (($lines -join "`r`n") + "`r`n"), $Utf8NoBom)
}

# Service definition from the template.
$configLocation = 'file:' + ($DataDir.Replace('\', '/').TrimEnd('/')) + '/'
$xml = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'svcmon-hub.xml'))
$values = @{
    '@JAVA@'            = $java
    '@JAR@'             = Join-Path $InstallDir "$ServiceName.jar"
    '@DATA_DIR@'        = $DataDir
    '@CONFIG_LOCATION@' = $configLocation
}
foreach ($key in $values.Keys) { $xml = $xml.Replace($key, [System.Security.SecurityElement]::Escape($values[$key])) }
[System.IO.File]::WriteAllText((Join-Path $InstallDir "$ServiceName.xml"), $xml, $Utf8NoBom)

try {
    & $wrapper install
    if ($LASTEXITCODE -ne 0) { throw "svcmon-hub.exe install failed (exit $LASTEXITCODE)." }
    # Run as a virtual account of its own instead of SYSTEM; it needs no password.
    & sc.exe config $ServiceName obj= "NT SERVICE\$ServiceName" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "sc config failed (exit $LASTEXITCODE)." }
    Lock-Folder -Path $InstallDir -ServiceRights 'RX'
    Lock-Folder -Path $DataDir -ServiceRights 'M'

    Start-Service -Name $ServiceName
    $url = "http://127.0.0.1:$Port"
    $up = $false
    for ($i = 0; $i -lt 60 -and -not $up; $i++) {
        try { Invoke-RestMethod -Uri "$url/api/v1/health" -TimeoutSec 3 | Out-Null; $up = $true } catch { Start-Sleep -Seconds 1 }
    }
    if (-not $up) { throw "The hub did not answer on $url within 60 seconds; see the logs in $DataDir\logs." }

    if ($token) {
        $ok = $false
        for ($i = 0; $i -lt 10 -and -not $ok; $i++) {
            try { Invoke-RestMethod -Uri "$url/api/v1/hub" -Headers @{ Authorization = "Bearer $token" } -TimeoutSec 3 | Out-Null; $ok = $true } catch { Start-Sleep -Seconds 1 }
        }
        if (-not $ok) { throw "The hub is up but did not accept its new admin token; see the logs in $DataDir\logs." }
    }
} finally {
    # Never leave the bootstrap token in the settings file, whatever happened.
    if ($token -and (Test-Path -LiteralPath $conf)) {
        $kept = Get-Content -LiteralPath $conf -Encoding UTF8 | Where-Object { $_ -notmatch '^  bootstrap-admin-token:' }
        [System.IO.File]::WriteAllText($conf, (($kept -join "`r`n") + "`r`n"), $Utf8NoBom)
    }
}

Write-Host ''
Write-Host "Service Monitor hub is running: $url  (service $ServiceName, starts at boot)"
Write-Host "  settings  $conf"
Write-Host "  database  $(Join-Path $DataDir 'data')"
Write-Host "  logs      $(Join-Path $DataDir 'logs')"
if ($token) {
    Write-Host ''
    Write-Host 'Admin token (shown once, store it somewhere safe; only its hash is kept):'
    Write-Host "  $token"
} elseif ($existing -and (Test-Path -LiteralPath $db)) {
    Write-Host 'Upgraded; the existing database and admin token are unchanged.'
} else {
    Write-Host 'No admin token was created by this run. A new database prints one to the hub log on first start'
    Write-Host "(search $(Join-Path $DataDir 'logs') for 'New admin token'); for an existing database keep the token you have."
}
