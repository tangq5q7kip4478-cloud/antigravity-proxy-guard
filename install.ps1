#requires -Version 5.1
<#
  install.ps1 - install ProxyGate for Antigravity.

  What it does:
    * copies the launcher to %LOCALAPPDATA%\ProxyGate
    * finds Antigravity.exe
    * creates "Antigravity (Proxy)" shortcuts on the Desktop / Start Menu
    * optionally adds the outbound firewall backstop (asks for UAC)

  Usage:
    powershell -ExecutionPolicy Bypass -File install.ps1 [-ProxyPort 7890] [-EnableFirewall] [-ReplaceExisting]

  Nothing is installed system-wide; uninstall.ps1 removes everything again.
#>
[CmdletBinding()]
param(
    [int]$ProxyPort = 7890,
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'ProxyGate'),
    [string]$ExePath = '',
    [switch]$EnableFirewall,
    # Rename an existing "Antigravity.lnk" (Desktop + Start Menu) to *.lnk.bak-proxygate
    # and point the original shortcut at ProxyGate, so every launch goes through it.
    [switch]$ReplaceExisting,
    [switch]$NoDesktopShortcut,
    [switch]$NoStartMenuShortcut
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$PS   = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"

function Find-Antigravity {
    $cands = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Antigravity\Antigravity.exe'),
        (Join-Path $env:ProgramFiles 'Antigravity\Antigravity.exe')
    )
    if (${env:ProgramFiles(x86)}) { $cands += (Join-Path ${env:ProgramFiles(x86)} 'Antigravity\Antigravity.exe') }
    foreach ($c in $cands) { if (Test-Path $c) { return $c } }
    foreach ($root in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
                        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
                        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')) {
        Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
            $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
            if ($p -and $p.DisplayName -match 'Antigravity' -and $p.DisplayIcon) {
                $icon = ($p.DisplayIcon -split ',')[0].Trim('"')
                if ($icon -like '*.exe' -and (Test-Path $icon)) { return $icon }
            }
        }
    }
    return ''
}

function New-Shortcut([string]$path, [string]$target, [string]$arguments, [string]$icon, [string]$desc) {
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut($path)
    $lnk.TargetPath       = $target
    $lnk.Arguments        = $arguments
    $lnk.WorkingDirectory = Split-Path -Parent $target
    if ($icon -and (Test-Path $icon)) { $lnk.IconLocation = "$icon,0" }
    $lnk.Description      = $desc
    $lnk.Save()
}

# ---- 1. files ----------------------------------------------------------
if (-not (Test-Path $InstallDir)) { New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null }
foreach ($f in @('ProxyGate.ps1', 'Firewall.ps1')) {
    $src = Join-Path $here ('src\' + $f)
    if (-not (Test-Path $src)) { throw "Missing $src - run install.ps1 from the repository root." }
    Copy-Item $src (Join-Path $InstallDir $f) -Force
}
Write-Host ("Installed to : {0}" -f $InstallDir)

# ---- 2. locate Antigravity --------------------------------------------
$exe = $ExePath
if (-not $exe) { $exe = Find-Antigravity }
if (-not $exe -or -not (Test-Path $exe)) {
    throw 'Could not find Antigravity.exe. Install Antigravity first, or pass -ExePath "C:\path\to\Antigravity.exe".'
}
Write-Host ("Antigravity  : {0}" -f $exe)

# ---- 3. shortcuts ------------------------------------------------------
$gate     = Join-Path $InstallDir 'ProxyGate.ps1'
$gateArgs = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -App antigravity -ProxyPort {1} -ExePath "{2}"' -f $gate, $ProxyPort, $exe
$lnkName  = 'Antigravity (Proxy).lnk'

$desktop = [Environment]::GetFolderPath('Desktop')
$startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'

if (-not $NoDesktopShortcut) {
    New-Shortcut (Join-Path $desktop $lnkName) $PS $gateArgs $exe 'Launch Antigravity through the local proxy (refuses to start without it)'
    Write-Host ("Shortcut     : {0}" -f (Join-Path $desktop $lnkName))
}
if (-not $NoStartMenuShortcut) {
    New-Shortcut (Join-Path $startMenu $lnkName) $PS $gateArgs $exe 'Launch Antigravity through the local proxy (refuses to start without it)'
    Write-Host ("Shortcut     : {0}" -f (Join-Path $startMenu $lnkName))
}

# ---- 4. optionally take over the original shortcuts --------------------
if ($ReplaceExisting) {
    $wsObj = New-Object -ComObject WScript.Shell
    foreach ($dir in @($desktop, $startMenu, (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'))) {
        $orig = Join-Path $dir 'Antigravity.lnk'
        if (-not (Test-Path $orig)) { continue }

        $curArgs = ''
        try { $curArgs = $wsObj.CreateShortcut($orig).Arguments } catch { }
        if ($curArgs -and $curArgs.ToLower().Contains($InstallDir.ToLower())) {
            Write-Host ("Already gated: {0}" -f $orig)
            continue
        }

        $bak = $orig + '.bak-proxygate'
        if (-not (Test-Path $bak)) { Copy-Item $orig $bak -Force }
        New-Shortcut $orig $PS $gateArgs $exe 'Antigravity (via ProxyGate)'
        Write-Host ("Replaced     : {0}  (backup: {1})" -f $orig, $bak)
    }
    Write-Host 'Note: taskbar pins captured before this change may still point at the exe; unpin and re-pin them once.'
}

# ---- 5. optional firewall backstop ------------------------------------
if ($EnableFirewall) {
    Write-Host 'Adding firewall rules (UAC prompt follows)...'
    & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $InstallDir 'Firewall.ps1') -AppPath $exe
} else {
    Write-Host 'Firewall backstop not enabled (re-run with -EnableFirewall, or run Firewall.ps1 later).'
}

Write-Host ''
Write-Host 'Done. Use the "Antigravity (Proxy)" shortcut from now on.'
Write-Host 'Self-test any time:  powershell -ExecutionPolicy Bypass -File "' -NoNewline
Write-Host ($gate + '" -CheckOnly')