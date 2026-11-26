#requires -Version 5.1
<#
  ProxyGate - launch Antigravity only when a working local proxy exists.

  1) gate    : check 127.0.0.1:<port> is listening, that HTTP through it works,
               and that the proxied exit IP differs from the direct exit IP.
               If any check fails -> message box, exit 1, app never starts.
  2) launch  : set HTTP(S)_PROXY / ALL_PROXY (Go parts of Antigravity only read
               env vars), start Antigravity.exe with Chromium proxy flags.
  3) verify  : wait for connections to the proxy port, then look for any
               non-loopback connection / UDP endpoint from the app process tree
               (= traffic that bypassed the proxy).

  Usage: powershell -ExecutionPolicy Bypass -File ProxyGate.ps1 [-CheckOnly]
#>
[CmdletBinding()]
param(
    [ValidateSet('antigravity')]
    [string]$App = 'antigravity',

    [string]$ProxyHost = '127.0.0.1',
    [int]$ProxyPort = 7890,

    # Optional: force the Antigravity.exe path instead of auto-detecting it.
    [string]$ExePath = '',

    # Extra Chromium switches appended to the launch command line.
    [string]$ExtraArgs = '',

    # Only run the gate check (prints a PASS line, never launches anything).
    [switch]$CheckOnly,

    # Never show message boxes (for scheduled tasks / CI); results go to the log.
    [switch]$NonInteractive
)

$ErrorActionPreference = 'Stop'

$Proxy    = 'http://{0}:{1}' -f $ProxyHost, $ProxyPort
$TestUrl  = 'https://www.gstatic.com/generate_204'
$IpUrl    = 'https://api.ipify.org'

$LogDir = Join-Path $env:LOCALAPPDATA 'ProxyGate'
if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
$LogFile = Join-Path $LogDir 'proxylog.txt'

function Write-Log([string]$msg) {
    $line = '{0}  [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $App, $msg
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch { }
}

function Show-Box([string]$title, [string]$msg, [string]$icon = 'Error') {
    if ($NonInteractive) { Write-Host ('[{0}] {1}' -f $title, $msg); Write-Log ('BOX[{0}] {1}' -f $title, ($msg -replace "`n", ' | ')); return }
    try { Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop } catch { }
    try {
        $ic = [System.Windows.Forms.MessageBoxIcon]$icon
        [void][System.Windows.Forms.MessageBox]::Show($msg, $title,
            [System.Windows.Forms.MessageBoxButtons]::OK, $ic)
    } catch { Write-Host $msg; Write-Host 'Press Enter to exit'; [void][Console]::ReadLine() }
}

function Ask-Close([string]$name) {
    if ($NonInteractive) { return $false }
    try { Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop } catch { }
    try {
        $r = [System.Windows.Forms.MessageBox]::Show(
            ("$name is already running.`n`nIt may have been started without the proxy.`nClose it and relaunch through the proxy?"),
            'ProxyGate', [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question)
        return ($r -eq [System.Windows.Forms.DialogResult]::Yes)
    } catch { return $false }
}

function Stop-WithError([string]$msg) {
    Write-Log ('DENY: ' + $msg)
    if (-not $CheckOnly) { Show-Box 'ProxyGate blocked the launch' ("No working proxy - nothing was started.`n`n" + $msg) }
    else { Write-Host ("FAIL  " + $msg) }
    exit 1
}

function Test-LocalPort([int]$timeoutMs = 800) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect($ProxyHost, $ProxyPort, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($timeoutMs)) { return $false }
        $client.EndConnect($iar)
        return $true
    } catch { return $false } finally { $client.Close() }
}

function Invoke-Curl([string[]]$curlArgs) {
    if (-not (Get-Command curl.exe -ErrorAction SilentlyContinue)) { return '' }
    $out = & curl.exe @curlArgs 2>$null
    if ($null -eq $out) { return '' }
    return (($out | ForEach-Object { "$_" }) -join "`n").Trim()
}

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

# ---------------------------------------------------------------- 1. gate
# Some toolchains leave ELECTRON_RUN_AS_NODE=1 in the environment; with it an
# Electron app degrades into plain node and exits immediately.
if ($env:ELECTRON_RUN_AS_NODE) {
    Remove-Item Env:ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue
    Write-Log 'clean-env ELECTRON_RUN_AS_NODE removed'
}

if (-not (Test-LocalPort)) {
    Stop-WithError ("Nothing is listening on {0}.`nStart FlClash (or any local proxy), make sure its mixed port is {1} and it is running, then try again." -f $Proxy, $ProxyPort)
}

$code = Invoke-Curl @('-s', '-m', '12', '-x', $Proxy, '-o', 'NUL', '-w', '%{http_code}', $TestUrl)
if ($code -ne '204') {
    Stop-WithError ("Port {0} is open but HTTP through it failed (got '{1}').`nPick a working node in FlClash / check that the subscription is still valid." -f $ProxyPort, $code)
}

$viaProxy = Invoke-Curl @('-s', '-m', '12', '-x', $Proxy, $IpUrl)
if (-not ($viaProxy -match '^\d{1,3}(\.\d{1,3}){3}$')) {
    Stop-WithError ("Could not read the exit IP through the proxy at {0} - the proxy chain is broken." -f $Proxy)
}

$direct = Invoke-Curl @('-s', '-m', '5', '--noproxy', '*', $IpUrl)
if (-not ($direct -match '^\d{1,3}(\.\d{1,3}){3}$')) { $direct = 'unknown' }
if ($direct -eq $viaProxy) {
    Stop-WithError ("Proxy exit IP equals the direct exit IP ({0}) - traffic is not going through a node (DIRECT rule or a broken node)." -f $viaProxy)
}

Write-Log ("PASS  proxy-ok  exit={0}  direct={1}" -f $viaProxy, $direct)

if ($CheckOnly) {
    Write-Host ("PASS  exit={0}  direct={1}  proxy={2}" -f $viaProxy, $direct, $Proxy)
    exit 0
}

# ---------------------------------------------------------------- 2. launch
$exe = $ExePath
if (-not $exe) { $exe = Find-Antigravity }
if (-not $exe -or -not (Test-Path $exe)) {
    Stop-WithError ("Could not find Antigravity.exe.`nPass it explicitly: -ExePath ""C:\path\to\Antigravity.exe""")
}

$procName = [IO.Path]::GetFileNameWithoutExtension($exe)
$running = @(Get-Process -Name $procName -ErrorAction SilentlyContinue | Where-Object {
    try { $_.Path -and ($_.Path -eq $exe) } catch { $false }
})
if ($running) {
    if (-not (Ask-Close $procName)) { Write-Log 'CANCEL: user kept the existing instance'; exit 0 }
    $running | Stop-Process -Force
    Start-Sleep -Seconds 2
}

# --proxy-server        proxy for the Chromium UI process
# --disable-quic        QUIC runs over UDP/443 and therefore bypasses an HTTP
#                       proxy - the most common way an app leaks its real IP
# --force-webrtc-...    WebRTC may not fall back to unproxied UDP
# --dns-prefetch-disable / --no-pings   fewer DNS / ICMP side channels
# language_server.exe (Go) ignores every flag above and only reads env vars.
$argList = @(
    "--proxy-server=$Proxy",
    '--remote-debugging-port=0',
    '--disable-quic',
    '--force-webrtc-ip-handling-policy=disable_non_proxied_udp',
    '--dns-prefetch-disable',
    '--no-pings'
)
if ($ExtraArgs) { $argList += $ExtraArgs.Split(' ') }

$env:HTTP_PROXY = $Proxy; $env:HTTPS_PROXY = $Proxy; $env:ALL_PROXY = $Proxy
$env:http_proxy = $Proxy; $env:https_proxy = $Proxy; $env:all_proxy = $Proxy
$env:NO_PROXY = 'localhost,127.0.0.1,::1'
$env:no_proxy = $env:NO_PROXY

$p = Start-Process -FilePath $exe -ArgumentList $argList -PassThru
Write-Log ("LAUNCH pid={0} exe={1}" -f $p.Id, $exe)

# ---------------------------------------------------------------- 3. verify
$exeDir  = Split-Path -Parent $exe
$exeName = [IO.Path]::GetFileNameWithoutExtension($exe)

function Get-ProcessTree([int[]]$roots) {
    $tree = @($roots)
    $procs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
    for ($round = 0; $round -lt 3; $round++) {
        $tree += @($procs | Where-Object { $tree -contains $_.ParentProcessId } |
                   Select-Object -ExpandProperty ProcessId)
    }
    # processes of the same installation (language_server.exe and friends)
    $tree += @($procs | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($exeDir, 'OrdinalIgnoreCase') } |
               Select-Object -ExpandProperty ProcessId)
    return ($tree | Sort-Object -Unique)
}

$conns = @()
for ($i = 0; $i -lt 4; $i++) {
    Start-Sleep -Seconds 5
    try {
        $tree  = Get-ProcessTree @($p.Id)
        $conns = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue |
                   Where-Object { $tree -contains $_.OwningProcess -and $_.RemotePort -eq $ProxyPort })
    } catch { }
    if ($conns.Count -gt 0) { break }
}

if ($conns.Count -gt 0) {
    Write-Log ("VERIFY ok  connections-to-proxy={0}" -f $conns.Count)
} else {
    Write-Log 'VERIFY warn  no connection to the proxy port within 20s'
    Show-Box 'Started, but no proxy connection seen' ("Antigravity is running but did not connect to {0} within 20 seconds.`n`nIf it has not needed the network yet this is harmless. If it complains about being offline, check that FlClash is running and relaunch from the ProxyGate shortcut." -f $Proxy) 'Warning'
}

# Any established non-loopback connection from these processes bypassed the
# proxy and can expose the real region - that is the thing we care about.
try {
    $tree = Get-ProcessTree @($p.Id)
    $leak = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue |
              Where-Object { $tree -contains $_.OwningProcess -and $_.RemoteAddress -notmatch '^(127\.|::1|0\.0\.0\.0)' })
    $udp  = @(Get-NetUDPEndpoint -ErrorAction SilentlyContinue |
              Where-Object { $tree -contains $_.OwningProcess -and $_.LocalPort -gt 0 })

    if ($leak.Count -gt 0) {
        $targets = ($leak | ForEach-Object { '{0}:{1}' -f $_.RemoteAddress, $_.RemotePort } | Sort-Object -Unique) -join ', '
        Write-Log ("LEAK  direct-connections={0} -> {1}" -f $leak.Count, $targets)
        Show-Box 'Traffic bypassing the proxy detected!' ("These connections do not go through {0} and may leak your real region:`n{1}`n`nClose the app and relaunch it from the ProxyGate shortcut. Enable the firewall option if this keeps happening." -f $Proxy, $targets) 'Warning'
    } else {
        Write-Log 'VERIFY ok  no direct connection'
    }
    if ($udp.Count -gt 0) { Write-Log ("VERIFY info  udp-local-ports={0}" -f $udp.Count) }
} catch { }

exit 0