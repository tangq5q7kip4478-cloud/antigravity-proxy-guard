#requires -Version 5.1
<#
  ProxyGate —— 只有本地代理可用时才允许启动 Antigravity。

  1) 闸门：确认 127.0.0.1:<端口> 在监听、经它发 HTTP 能通、且代理出口 IP 与直连出口
           IP 不同；任一项不满足就弹框并 exit 1，程序根本不会启动。
  2) 启动：写入 HTTP(S)_PROXY / ALL_PROXY（Antigravity 的 Go 部分只认环境变量），
           再用 Chromium 代理参数启动 Antigravity.exe。
  3) 复核：等它连上代理端口，然后检查进程树里有没有非回环连接 / UDP 端点
           （= 绕过代理的流量）。

  Usage: powershell -ExecutionPolicy Bypass -File ProxyGate.ps1 [-CheckOnly] [-AllowTun]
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
    [switch]$NonInteractive,

    # TUN / 虚拟网卡模式的代理（Clash Verge、mihomo、sing-box、FlClash 的 TUN）。
    # 开了 TUN 之后连“直连”请求也会被隧道接管，出口 IP 比较就失去意义；
    # 此时改为「必须有 TUN 网卡且默认路由走它」，并在启动后逐条校验连接是否真的从该网卡出。
    [switch]$AllowTun
)

$ErrorActionPreference = 'Stop'

$Proxy    = 'http://{0}:{1}' -f $ProxyHost, $ProxyPort
$TestUrl  = 'https://www.gstatic.com/generate_204'
$IpUrl    = 'https://api.ipify.org'          # 经代理读出口 IP
# 直连出口 IP 的探测点：ipify 在裸连时经常超时，先试国内纯文本回显，再回落到 ipify。
$DirectIpUrl = @(
    'http://ip.3322.net',
    'http://members.3322.org/dyndns/getip',
    'https://api.ipify.org'
)
$script:TunAlias = $null                     # 命中 TUN 模式时填网卡名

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
    } catch { Write-Host $msg; Write-Host '按回车键退出'; [void][Console]::ReadLine() }
}

function Ask-Close([string]$name) {
    if ($NonInteractive) { return $false }
    try { Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop } catch { }
    try {
        $r = [System.Windows.Forms.MessageBox]::Show(
            ("$name 已经在运行。`n`n它可能是没走代理启动的。`n关掉它，改从代理重新启动吗？"),
            'ProxyGate', [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question)
        return ($r -eq [System.Windows.Forms.DialogResult]::Yes)
    } catch { return $false }
}

function Stop-WithError([string]$msg) {
    Write-Log ('DENY: ' + $msg)
    if (-not $CheckOnly) { Show-Box 'ProxyGate 已阻止启动' ("代理不可用，没有启动任何程序。`n`n" + $msg) }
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
    Stop-WithError ("端口 {0} 上没有程序在监听。`n请先启动 FlClash（或其它本地代理），确认 mixed 端口是 {1} 且已在运行，再试一次。" -f $Proxy, $ProxyPort)
}

$code = Invoke-Curl @('-s', '-m', '12', '-x', $Proxy, '-o', 'NUL', '-w', '%{http_code}', $TestUrl)
if ($code -ne '204') {
    Stop-WithError ("端口 {0} 是通的，但经它发 HTTP 请求失败（返回 '{1}'）。`n请在 FlClash 里换一个可用节点，或检查订阅是否还有效。" -f $ProxyPort, $code)
}

$viaProxy = Invoke-Curl @('-s', '-m', '12', '-x', $Proxy, $IpUrl)
if (-not ($viaProxy -match '^\d{1,3}(\.\d{1,3}){3}$')) {
    Stop-WithError ("无法通过代理 {0} 读到出口 IP —— 代理链本身是坏的。" -f $Proxy)
}

$direct = ''
foreach ($u in $DirectIpUrl) {
    $probe = Invoke-Curl @('-s', '-m', '6', '--noproxy', '*', $u)
    if ($probe -match '^\d{1,3}(\.\d{1,3}){3}$') {
        $direct = $probe
        Write-Log ("direct-probe ok  url={0}  ip={1}" -f $u, $probe)
        break
    }
    Write-Log ("direct-probe miss  url={0}" -f $u)
}
if (-not ($direct -match '^\d{1,3}(\.\d{1,3}){3}$')) {
    $direct = 'unknown'
    Write-Log 'direct-probe failed  all direct urls unusable -> direct=unknown'
}

if ($direct -eq $viaProxy) {
    if (-not $AllowTun) {
        Stop-WithError ("代理出口 IP 与直连出口 IP 相同（{0}）—— 流量没有走节点（命中 DIRECT 规则或节点不通）。`n`n如果你用的是 TUN 模式，请加 -AllowTun 参数。" -f $viaProxy)
    }
    # TUN 模式下“直连”也被隧道接管，相等属于正常；但必须真有 TUN 网卡，且默认路由在它上面。
    $tunAdapter = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq 'Up' -and ($_.InterfaceDescription -match 'Tunnel|TAP|WinTun|WireGuard|Meta|Mihomo|Clash|sing-box|singbox|utun')
    })
    if ($tunAdapter.Count -eq 0) {
        Stop-WithError ("代理出口 IP 与直连出口 IP 相同（{0}），又没有任何 TUN 虚拟网卡在运行 —— 没有东西可以信任。" -f $viaProxy)
    }
    $script:TunAlias = ($tunAdapter | Select-Object -First 1).Name
    $defaultVia = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
                    Where-Object { $_.InterfaceAlias -eq $script:TunAlias })
    if ($defaultVia.Count -eq 0) {
        Stop-WithError ("检测到 TUN 网卡（{0}），但默认路由不在它上面 —— 隧道没有接管你的流量。" -f $script:TunAlias)
    }
    Write-Log ("PASS  tun-mode  exit={0}  adapter={1}" -f $viaProxy, $script:TunAlias)
}

$modeTag = if ($script:TunAlias) { 'tun=' + $script:TunAlias } else { 'mode=http' }
Write-Log ("PASS  proxy-ok  exit={0}  direct={1}  {2}" -f $viaProxy, $direct, $modeTag)

if ($CheckOnly) {
    Write-Host ("PASS  exit={0}  direct={1}  proxy={2}  {3}" -f $viaProxy, $direct, $Proxy, $modeTag)
    exit 0
}

# ---------------------------------------------------------------- 2. launch
$exe = $ExePath
if (-not $exe) { $exe = Find-Antigravity }
if (-not $exe -or -not (Test-Path $exe)) {
    Stop-WithError ("找不到 Antigravity.exe。`n可以用 -ExePath ""C:\路径\Antigravity.exe"" 显式指定。")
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
if ($script:TunAlias) {
    # TUN 模式：应用直接连真实地址，由隧道转发，没有“连到代理端口”这种预期。
    for ($i = 0; $i -lt 4; $i++) {
        Start-Sleep -Seconds 5
        try {
            $tree  = Get-ProcessTree @($p.Id)
            $conns = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue |
                       Where-Object { $tree -contains $_.OwningProcess -and $_.RemoteAddress -notmatch '^(127\.|::1|0\.0\.0\.0)' })
        } catch { }
        if ($conns.Count -gt 0) { break }
    }
    if ($conns.Count -gt 0) {
        Write-Log ("VERIFY ok  tun-mode  outbound={0}" -f $conns.Count)
    } else {
        Write-Log 'VERIFY warn  tun-mode  20 秒内没有看到任何出站连接'
    }
} else {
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
        Show-Box '已启动，但没看到代理连接' ("Antigravity 已经打开，但 20 秒内没有连到 {0}。`n`n如果它暂时还没联网，可以忽略；如果它提示离线，请确认 FlClash 在运行，然后从 ProxyGate 快捷方式重开。" -f $Proxy) 'Warning'
    }
}

# Any established non-loopback connection from these processes bypassed the
# proxy and can expose the real region - that is the thing we care about.
try {
    $tree = Get-ProcessTree @($p.Id)
    $leak = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue |
              Where-Object { $tree -contains $_.OwningProcess -and $_.RemoteAddress -notmatch '^(127\.|::1|0\.0\.0\.0)' })
    if ($script:TunAlias) {
        # TUN 模式：一条连接只有“从别的网卡出去”才算泄漏，逐条问路由表。
        $filtered = @()
        foreach ($c in $leak) {
            $ifAlias = 'unknown'
            try {
                $rt = @(Find-NetRoute -RemoteIPAddress $c.RemoteAddress -ErrorAction Stop)
                if ($rt.Count -gt 0) { $ifAlias = ($rt | Select-Object -First 1).InterfaceAlias }
            } catch { }
            if ($ifAlias -ne $script:TunAlias) {
                $filtered += [pscustomobject]@{ RemoteAddress = $c.RemoteAddress; RemotePort = $c.RemotePort; IfAlias = $ifAlias }
            }
        }
        $leak = $filtered
    }
    $udp  = @(Get-NetUDPEndpoint -ErrorAction SilentlyContinue |
              Where-Object { $tree -contains $_.OwningProcess -and $_.LocalPort -gt 0 })

    if ($leak.Count -gt 0) {
        $targets = ($leak | ForEach-Object {
            if ($_.PSObject.Properties.Name -contains 'IfAlias') { '{0}:{1}（经 {2}）' -f $_.RemoteAddress, $_.RemotePort, $_.IfAlias }
            else { '{0}:{1}' -f $_.RemoteAddress, $_.RemotePort }
        } | Sort-Object -Unique) -join ', '
        Write-Log ("LEAK  direct-connections={0} -> {1}" -f $leak.Count, $targets)
        Show-Box '检测到绕过代理的直连！' ("这些连接没有经过 {0}，可能暴露你的真实地区：`n{1}`n`n请关掉程序，改从 ProxyGate 快捷方式重新打开。如果反复出现，建议启用防火墙兜底。" -f $Proxy, $targets) 'Warning'
    } else {
        Write-Log 'VERIFY ok  no direct connection'
    }
    if ($udp.Count -gt 0) { Write-Log ("VERIFY info  udp-local-ports={0}" -f $udp.Count) }
} catch { }

exit 0