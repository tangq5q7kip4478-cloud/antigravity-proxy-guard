#requires -Version 5.1
<#
  uninstall.ps1 - 卸载 install.ps1 装的所有东西。

    * 删除 “Antigravity (Proxy)” 快捷方式（桌面 + 开始菜单）
    * 用 *.lnk.bak-proxygate 还原被接管的原始快捷方式
    * 删除 ProxyGate 防火墙规则（会弹 UAC）
    * 删除 %LOCALAPPDATA%\ProxyGate（-KeepLog 可保留 proxylog.txt）

  只处理确实指向本次安装的快捷方式，不会误改别人做的启动器。

  用法：powershell -ExecutionPolicy Bypass -File uninstall.ps1 [-KeepLog]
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
$taskbar   = Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
$lnkName   = 'Antigravity (Proxy).lnk'
$ws = New-Object -ComObject WScript.Shell

function Get-Lnk([string]$path) {
    try { return $ws.CreateShortcut($path) } catch { return $null }
}
# 目标程序在安装目录下，或参数里带安装目录，都算“我们的”。
function Is-Ours([string]$path) {
    if (-not (Test-Path $path)) { return $false }
    $lnk = Get-Lnk $path
    if (-not $lnk) { return $false }
    $dir = $InstallDir.ToLower()
    if ($lnk.TargetPath -and $lnk.TargetPath.ToLower().StartsWith($dir)) { return $true }
    if ($lnk.Arguments  -and $lnk.Arguments.ToLower().Contains($dir))  { return $true }
    return $false
}

Write-Host '== ProxyGate 卸载 ==' -ForegroundColor Cyan

foreach ($dir in @($desktop, $startMenu, $taskbar)) {
    $lnk = Join-Path $dir $lnkName
    if (Is-Ours $lnk) { Remove-Item $lnk -Force; Write-Host ("已删除快捷方式 : {0}" -f $lnk) }

    $orig = Join-Path $dir 'Antigravity.lnk'
    $bak  = $orig + '.bak-proxygate'
    if ((Test-Path $bak) -and (Is-Ours $orig)) {
        Copy-Item $bak $orig -Force
        Remove-Item $bak -Force
        Write-Host ("已还原         : {0}" -f $orig)
    } elseif (Test-Path $bak) {
        Write-Host ("保持不动       : {0}（看起来不是 ProxyGate 改的）" -f $orig)
    }
}

# 防火墙规则需要提权，Firewall.ps1 会自己弹 UAC
$fw = Join-Path $InstallDir 'Firewall.ps1'
if (Test-Path $fw) {
    Write-Host '正在删除防火墙规则（会弹 UAC）……'
    & $PS -NoProfile -ExecutionPolicy Bypass -File $fw -Revert
}

if (Test-Path $InstallDir) {
    if ($KeepLog) {
        Get-ChildItem $InstallDir | Where-Object { $_.Name -ne 'proxylog.txt' } | Remove-Item -Recurse -Force
        Write-Host ("保留日志 : {0}" -f (Join-Path $InstallDir 'proxylog.txt'))
    } else {
        Remove-Item $InstallDir -Recurse -Force
        Write-Host ("已删除   : {0}" -f $InstallDir)
    }
}

Write-Host '卸载完成，Antigravity 本身没有被改动。'