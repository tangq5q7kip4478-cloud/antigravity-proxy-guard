#requires -Version 5.1
<#
  install.ps1 - 安装 ProxyGate（Antigravity 代理闸门）。

  做四件事：
    * 把闸门、防火墙脚本、原生启动器复制到 %LOCALAPPDATA%\ProxyGate
    * 找到 Antigravity.exe，生成 antigravity-proxy.ini
    * 在桌面 / 开始菜单创建 “Antigravity (Proxy)” 快捷方式（指向原生启动器，
      不会闪黑框；固定到任务栏后与运行窗口合并成一个图标）
    * 可选：加出站防火墙兜底（会弹 UAC）

  用法：
    powershell -ExecutionPolicy Bypass -File install.ps1 [-ProxyPort 7890] [-EnableFirewall] [-ReplaceExisting]

  全部装到用户目录，不写系统目录；uninstall.ps1 可完整还原。
#>
[CmdletBinding()]
param(
    [int]$ProxyPort = 7890,
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'ProxyGate'),
    [string]$ExePath = '',
    [switch]$EnableFirewall,
    # 把已有的 Antigravity.lnk（桌面 / 开始菜单 / 任务栏固定项）备份成 *.lnk.bak-proxygate，
    # 并改成走 ProxyGate，这样任何入口启动都不会漏。
    [switch]$ReplaceExisting,
    [switch]$NoDesktopShortcut,
    [switch]$NoStartMenuShortcut,
    # 不用原生启动器，快捷方式退回 powershell.exe（会闪黑框，但不需要编译）
    [switch]$NoLauncher,
    # TUN 模式下“直连”也被隧道接管，出口 IP 相同属正常；默认允许。
    [bool]$AllowTun = $true
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$PS   = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$lnkName = 'Antigravity (Proxy).lnk'
$desktop   = [Environment]::GetFolderPath('Desktop')
$startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'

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

function New-Shortcut([string]$path, [string]$target, [string]$arguments, [string]$workDir, [string]$icon, [string]$desc) {
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut($path)
    $lnk.TargetPath       = $target
    $lnk.Arguments        = $arguments
    $lnk.WorkingDirectory = $workDir
    if ($icon -and (Test-Path $icon)) { $lnk.IconLocation = "$icon,0" }
    $lnk.Description      = $desc
    $lnk.Save()
}

Write-Host '== ProxyGate 安装 ==' -ForegroundColor Cyan

# ---- 1. 文件 -----------------------------------------------------------
if (-not (Test-Path $InstallDir)) { New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null }
foreach ($f in @('ProxyGate.ps1', 'Firewall.ps1')) {
    $src = Join-Path $here ('src\' + $f)
    if (-not (Test-Path $src)) { throw "缺少 $src —— 请在仓库根目录运行 install.ps1。" }
    Copy-Item $src (Join-Path $InstallDir $f) -Force
}
$gate = Join-Path $InstallDir 'ProxyGate.ps1'

# 原生启动器（可选：没有就从源码现编，编不了就退回 powershell 快捷方式）
$launcher = Join-Path $InstallDir 'Antigravity Proxy.exe'
$icoDst   = Join-Path $InstallDir 'antigravity.ico'
$launcherSrc = Join-Path $here 'launcher\dist\Antigravity Proxy.exe'
$icoSrc      = Join-Path $here 'launcher\dist\antigravity.ico'
if (-not (Test-Path $launcherSrc)) {
    $builder = Join-Path $here 'launcher\build.ps1'
    if (Test-Path $builder) {
        Write-Host '正在编译原生启动器……'
        try { & $PS -NoProfile -ExecutionPolicy Bypass -File $builder | Out-Host } catch { Write-Warning "编译失败：$($_.Exception.Message)" }
    }
}
if (Test-Path $launcherSrc) {
    Copy-Item $launcherSrc $launcher -Force
    if (Test-Path $icoSrc) { Copy-Item $icoSrc $icoDst -Force }
} else {
    Write-Warning '没有原生启动器，快捷方式将退回 powershell.exe（启动时会闪一下黑框）。'
}
Write-Host ("安装目录 : {0}" -f $InstallDir)

# ---- 2. 定位 Antigravity ----------------------------------------------
$exe = $ExePath
if (-not $exe) { $exe = Find-Antigravity }
if (-not $exe -or -not (Test-Path $exe)) {
    throw '找不到 Antigravity.exe。请先安装 Antigravity，或用 -ExePath "C:\路径\Antigravity.exe" 指定。'
}
Write-Host ("Antigravity : {0}" -f $exe)

# ---- 3. 写启动器配置 ---------------------------------------------------
$ini = Join-Path $InstallDir 'antigravity-proxy.ini'
$iniBody = @(
    '; ProxyGate 启动器配置'
    '; gate     = 闸门脚本（一般不用改）'
    '; app      = 预设名（antigravity）'
    '; port     = 本地混合代理端口'
    '; exe      = 要启动的 Antigravity.exe'
    '; extra    = 额外传给 Antigravity 的参数'
    '; aumid    = auto 表示用启动器自身路径做任务栏身份'
    '; allowtun = 1 表示允许 TUN 模式（出口 IP 与直连相同）'
    ("gate={0}" -f $gate)
    'app=antigravity'
    ("port={0}" -f $ProxyPort)
    ("exe={0}" -f $exe)
    'extra='
    'aumid=auto'
    ('allowtun=' + $(if ($AllowTun) { '1' } else { '0' }))
) -join "`r`n"
[IO.File]::WriteAllText($ini, $iniBody + "`r`n", (New-Object System.Text.UTF8Encoding($true)))
Write-Host ("配置文件 : {0}" -f $ini)

# ---- 4. 快捷方式 -------------------------------------------------------
$useLauncher = (-not $NoLauncher) -and (Test-Path $launcher)
if ($useLauncher) {
    $target = $launcher
    $lnkArgs = ''
    $work   = $InstallDir
    $icon   = if (Test-Path $icoDst) { $icoDst } else { $launcher }
} else {
    $target = $PS
    $lnkArgs = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -App antigravity -ProxyPort {1} -ExePath "{2}"' -f $gate, $ProxyPort, $exe
    $work   = $InstallDir
    $icon   = $exe
}
$desc = '通过本地代理启动 Antigravity；代理不可用时拒绝启动'

if (-not $NoDesktopShortcut) {
    $p = Join-Path $desktop $lnkName
    New-Shortcut $p $target $lnkArgs $work $icon $desc
    Write-Host ("桌面快捷方式 : {0}" -f $p)
}
if (-not $NoStartMenuShortcut) {
    $p = Join-Path $startMenu $lnkName
    New-Shortcut $p $target $lnkArgs $work $icon $desc
    Write-Host ("开始菜单     : {0}" -f $p)
}

# ---- 5. 接管已有入口 ---------------------------------------------------
if ($ReplaceExisting) {
    $wsObj = New-Object -ComObject WScript.Shell
    $dirs = @($desktop, $startMenu, (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'))
    foreach ($dir in $dirs) {
        $orig = Join-Path $dir 'Antigravity.lnk'
        if (-not (Test-Path $orig)) { continue }

        $curTarget = ''; $curArgs = ''
        try { $curTarget = $wsObj.CreateShortcut($orig).TargetPath; $curArgs = $wsObj.CreateShortcut($orig).Arguments } catch { }
        $isOurs = ($curArgs -and $curArgs.ToLower().Contains($InstallDir.ToLower())) -or
                  ($curTarget -and $curTarget.ToLower().StartsWith($InstallDir.ToLower()))
        if ($isOurs) {
            Write-Host ("已是闸门版，跳过 : {0}" -f $orig)
            continue
        }

        $bak = $orig + '.bak-proxygate'
        if (-not (Test-Path $bak)) { Copy-Item $orig $bak -Force }
        New-Shortcut $orig $target $lnkArgs $work $icon 'Antigravity（经 ProxyGate）'
        Write-Host ("已接管     : {0}  (备份: {1})" -f $orig, $bak)
    }
    Write-Host '提示：如果任务栏固定项是本次之前固定的，取消固定后重新固定一次即可。'
}

# ---- 6. 可选：防火墙兜底 ----------------------------------------------
if ($EnableFirewall) {
    Write-Host '正在添加防火墙规则（会弹 UAC）……'
    & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $InstallDir 'Firewall.ps1') -AppPath $exe
} else {
    Write-Host '未启用防火墙兜底（可加 -EnableFirewall 重跑，或以后单独运行 Firewall.ps1）。'
}

# ---- 7. 自检 -----------------------------------------------------------
if ($useLauncher) {
    Write-Host ''
    Write-Host '正在自检……'
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName  = $launcher
        $psi.Arguments = '--check'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError  = $true
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $done = $proc.WaitForExit(60000)
        if ($done) {
            $null = $proc.StandardOutput.ReadToEnd()
            $out = Join-Path $InstallDir 'check-last.txt'
            if (Test-Path $out) {
                Get-Content $out -Encoding UTF8 | Where-Object { $_ -match '^PASS|^exit=' } | ForEach-Object { Write-Host ("  " + $_) }
            }
            Write-Host ("  退出码 = {0}" -f $proc.ExitCode)
        } else {
            $proc.Kill()
            Write-Host '  超时（FlClash 没开？）'
        }
    } catch {
        Write-Warning ("自检没跑起来：{0}" -f $_.Exception.Message)
    }
}

Write-Host ''
Write-Host '完成。以后请用 “Antigravity (Proxy)” 快捷方式启动。' -ForegroundColor Green
Write-Host '随时自检： & "' -NoNewline
Write-Host ('{0}" --check' -f $launcher)