#requires -Version 5.1
<#
  uninstall.ps1 - remove everything install.ps1 added.

    * deletes the "Antigravity (Proxy)" shortcuts (Desktop + Start Menu)
    * restores the original shortcuts from *.lnk.bak-proxygate
    * removes the ProxyGate firewall rules (UAC)
    * deletes %LOCALAPPDATA%\ProxyGate (keeps proxylog.txt with -KeepLog)

  Shortcuts are only touched when they actually point at this installation, so
  running the uninstaller never rewrites a launcher it did not create.

  Usage: powershell -ExecutionPolicy Bypass -File uninstall.ps1 [-KeepLog]
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'ProxyGate'),
    [switch]$KeepLog
)

$ErrorActionPreference = 'Stop'
$PS = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$desktop   = [Environment]::GetFolderPath('Desktop')
$startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$ws = New-Object -ComObject WScript.Shell

function Get-LnkArgs([string]$path) {
    try { return $ws.CreateShortcut($path).Arguments } catch { return '' }
}
function Is-Ours([string]$path) {
    if (-not (Test-Path $path)) { return $false }
    $a = Get-LnkArgs $path
    return ($a -and $a.ToLower().Contains($InstallDir.ToLower()))
}

foreach ($dir in @($desktop, $startMenu)) {
    $lnk = Join-Path $dir 'Antigravity (Proxy).lnk'
    if (Is-Ours $lnk) { Remove-Item $lnk -Force; Write-Host ("Removed shortcut : {0}" -f $lnk) }

    $orig = Join-Path $dir 'Antigravity.lnk'
    $bak  = $orig + '.bak-proxygate'
    if ((Test-Path $bak) -and (Is-Ours $orig)) {
        Copy-Item $bak $orig -Force
        Remove-Item $bak -Force
        Write-Host ("Restored original: {0}" -f $orig)
    } elseif (Test-Path $bak) {
        Write-Host ("Left alone       : {0} (not a ProxyGate shortcut)" -f $orig)
    }
}

# firewall rules (needs elevation; Firewall.ps1 re-launches itself through UAC)
$fw = Join-Path $InstallDir 'Firewall.ps1'
if (Test-Path $fw) {
    Write-Host 'Removing firewall rules (UAC prompt follows)...'
    & $PS -NoProfile -ExecutionPolicy Bypass -File $fw -Revert
}

if (Test-Path $InstallDir) {
    if ($KeepLog) {
        Get-ChildItem $InstallDir | Where-Object { $_.Name -ne 'proxylog.txt' } | Remove-Item -Recurse -Force
        Write-Host ("Kept log: {0}" -f (Join-Path $InstallDir 'proxylog.txt'))
    } else {
        Remove-Item $InstallDir -Recurse -Force
        Write-Host ("Removed: {0}" -f $InstallDir)
    }
}

Write-Host 'Uninstalled. Antigravity itself was not touched.'