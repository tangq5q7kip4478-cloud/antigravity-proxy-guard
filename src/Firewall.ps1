#requires -Version 5.1
<#
  Firewall.ps1 - hard backstop for ProxyGate.

  Adds outbound-block Windows Firewall rules for every .exe of the Antigravity
  installation (= "this program may not talk to the Internet directly").

  Loopback traffic is not filtered by the Windows Filtering Platform, so the
  app can still reach the local proxy at 127.0.0.1:7890. Anything that tries to
  go out on its own (QUIC/UDP, WebRTC, a helper process that ignores the proxy
  settings) simply fails.

  Usage:  powershell -ExecutionPolicy Bypass -File Firewall.ps1 [-AppPath <dir>] [-Revert]
  It self-elevates through UAC.
#>
[CmdletBinding()]
param(
    # Installation directory or Antigravity.exe. Auto-detected when omitted.
    [string]$AppPath = '',
    # Remove the rules instead of adding them.
    [switch]$Revert,
    [string]$RulePrefix = 'ProxyGate-Block'
)

$ErrorActionPreference = 'Stop'

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal $id
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---- re-launch elevated -------------------------------------------------
if (-not (Test-Admin)) {
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $PSCommandPath
    if ($AppPath) { $argLine += ' -AppPath "{0}"' -f $AppPath }
    if ($Revert)  { $argLine += ' -Revert' }
    $argLine += ' -RulePrefix "{0}"' -f $RulePrefix
    Write-Host 'Requesting administrator rights (UAC)...'
    try { Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine -Verb RunAs | Out-Null }
    catch { Write-Host 'Elevation was cancelled - firewall rules were not changed.'; exit 1 }
    exit 0
}

function Find-Antigravity {
    $cands = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Antigravity\Antigravity.exe'),
        (Join-Path $env:ProgramFiles 'Antigravity\Antigravity.exe')
    )
    if (${env:ProgramFiles(x86)}) { $cands += (Join-Path ${env:ProgramFiles(x86)} 'Antigravity\Antigravity.exe') }
    foreach ($c in $cands) { if (Test-Path $c) { return $c } }
    return ''
}

# ---- remove ------------------------------------------------------------
if ($Revert) {
    $rules = @(Get-NetFirewallRule -ErrorAction SilentlyContinue |
               Where-Object { $_.DisplayName -like "$RulePrefix-*" })
    if ($rules.Count -eq 0) { Write-Host 'No ProxyGate firewall rules found - nothing to remove.'; exit 0 }
    foreach ($r in $rules) {
        try { Remove-NetFirewallRule -Name $r.Name -ErrorAction Stop } catch { Write-Host ("Could not remove {0}: {1}" -f $r.DisplayName, $_.Exception.Message) }
    }
    Write-Host ("Removed {0} firewall rule(s)." -f $rules.Count)
    exit 0
}

# ---- resolve the installation directory --------------------------------
$exe = $AppPath
if ($exe -and (Test-Path $exe -PathType Container)) { $exe = Join-Path $exe 'Antigravity.exe' }
if (-not $exe) { $exe = Find-Antigravity }
if (-not $exe -or -not (Test-Path $exe)) {
    Write-Host 'Could not find Antigravity.exe. Pass -AppPath "C:\path\to\antigravity".'
    exit 1
}
$dir = Split-Path -Parent $exe

$targets = @(Get-ChildItem -Path $dir -Filter '*.exe' -Recurse -ErrorAction SilentlyContinue |
             Select-Object -ExpandProperty FullName)
if ($targets.Count -eq 0) { Write-Host "No .exe found under $dir"; exit 1 }

$added = 0
foreach ($t in $targets) {
    $base = [IO.Path]::GetFileNameWithoutExtension($t)
    foreach ($proto in @('TCP', 'UDP')) {
        $name = '{0}-{1}-{2}' -f $RulePrefix, $base, $proto
        try {
            if (Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue) { continue }
            New-NetFirewallRule -DisplayName $name -Direction Outbound -Action Block `
                -Program $t -Protocol $proto -Profile Any -RemoteAddress 'Internet' | Out-Null
            $added++
        } catch { Write-Host ("Failed for {0} ({1}): {2}" -f $t, $proto, $_.Exception.Message) }
    }
}

Write-Host ("Install dir : {0}" -f $dir)
Write-Host ("Executables : {0}" -f $targets.Count)
Write-Host ("New rules   : {0}" -f $added)
Write-Host 'Loopback (127.0.0.1) is not filtered, so the local proxy still works.'
Write-Host 'Undo with: Firewall.ps1 -Revert'