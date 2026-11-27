#requires -Version 5.1
<#
  build.ps1 - 重新编译 ProxyGate 的原生启动器。

  产物写到脚本旁边的 dist\：
      dist\Antigravity Proxy.exe   复制到 %LOCALAPPDATA%\ProxyGate\
      dist\antigravity.ico         复制到 %LOCALAPPDATA%\ProxyGate\

  图标从已安装的 Antigravity.exe 里按 256/64/48/32/16 px 抽取，所以快捷方式和
  任务栏上的图案永远跟当前版本的应用一致。

  用法：
      powershell -ExecutionPolicy Bypass -File build.ps1 [-AntigravityExe <路径>] [-OutDir <目录>]
#>
[CmdletBinding()]
param(
    [string]$AntigravityExe,
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $AntigravityExe) { $AntigravityExe = Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe' }
if (-not $OutDir) { $OutDir = Join-Path $here 'dist' }

$csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw '找不到 csc.exe —— 需要 .NET Framework 4.x（Windows 10/11 自带）。' }
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }

# ---- 图标 ---------------------------------------------------------------
$ico = Join-Path $OutDir 'antigravity.ico'
if (-not (Test-Path $ico)) {
    if (-not (Test-Path $AntigravityExe)) { throw "找不到 Antigravity.exe：$AntigravityExe（用 -AntigravityExe 指定）" }
    Add-Type -AssemblyName System.Drawing
    Add-Type @"
using System;using System.Runtime.InteropServices;
public class IconX {
  [DllImport("user32.dll",EntryPoint="PrivateExtractIconsW",CharSet=CharSet.Unicode)]
  public static extern uint PrivateExtractIcons(string f,int idx,int cx,int cy,IntPtr[] h,uint[] id,uint n,uint fl);
}
"@
    $frames = @{}
    foreach ($s in 256, 64, 48, 32, 16) {
        $h = [IntPtr[]]::new(1); $id = [uint32[]]::new(1)
        [void][IconX]::PrivateExtractIcons($AntigravityExe, 0, $s, $s, $h, $id, 1, 0)
        if ($h[0] -eq [IntPtr]::Zero) { continue }
        $ic = [System.Drawing.Icon]::FromHandle($h[0]); $bmp = $ic.ToBitmap()
        $ms = New-Object System.IO.MemoryStream
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $frames[$s] = $ms.ToArray(); $bmp.Dispose(); $ic.Dispose()
    }
    $order = @(256, 64, 48, 32, 16) | Where-Object { $frames.ContainsKey($_) }
    if ($order.Count -eq 0) { throw '一个图标尺寸都没抽到。' }
    $fs = [System.IO.File]::Create($ico); $bw = New-Object System.IO.BinaryWriter($fs)
    $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$order.Count)
    $offset = 6 + 16 * $order.Count
    foreach ($s in $order) {
        $b = [byte]$(if ($s -ge 256) { 0 } else { $s })
        $bw.Write($b); $bw.Write($b); $bw.Write([byte]0); $bw.Write([byte]0)
        $bw.Write([uint16]1); $bw.Write([uint16]32)
        $bw.Write([uint32]$frames[$s].Length); $bw.Write([uint32]$offset); $offset += $frames[$s].Length
    }
    foreach ($s in $order) { $bw.Write($frames[$s]) }
    $bw.Flush(); $bw.Close(); $fs.Close()
    Write-Host ("icon    : {0} ({1} bytes, {2})" -f $ico, (Get-Item $ico).Length, ($order -join '/'))
}

# ---- 启动器 -------------------------------------------------------------
# 只依赖 System 与 System.Windows.Forms：任务栏身份直接取启动器自身路径，
# 不再跨进程读任务栏（UIA 在任务栏自动隐藏时会阻塞，是原方案退出慢的根因）。
$outExe = Join-Path $OutDir 'Antigravity Proxy.exe'
& $csc /nologo /target:winexe /platform:anycpu /optimize+ /codepage:65001 "/win32icon:$ico" "/out:$outExe" `
    /r:System.dll /r:System.Windows.Forms.dll (Join-Path $here 'Program.cs')
if ($LASTEXITCODE -ne 0) { throw "启动器编译失败（exit $LASTEXITCODE）" }
Write-Host ("launcher: {0} ({1} bytes)" -f $outExe, (Get-Item $outExe).Length)
Write-Host 'done.'