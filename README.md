# Antigravity Proxy Guard

让 **Antigravity**（Google 的 Antigravity IDE）只能通过你的本地代理上网：代理不可用时它根本打不开，从任务栏/快捷方式直启也绕不过去，并且会主动检出绕过代理的直连。

> 一个 Windows 小工具：原生启动器（无黑框、单任务栏图标）+ PowerShell 闸门 + 可选防火墙兜底。不改 Antigravity 本体，不改系统全局代理，卸载干净。

---

## 为什么需要它

Antigravity 是 Electron 壳 + Go 语言服务器（`resources\bin\language_server.exe`）的混合体，它的联网行为分两套，很容易漏掉一半：

| 部分 | 认什么 | 后果 |
| --- | --- | --- |
| Chromium UI 进程 | `--proxy-server` 参数 / 系统代理 | 一般没问题 |
| **`language_server.exe`（Go）** | **只认 `HTTP_PROXY` / `HTTPS_PROXY` 环境变量** | 从普通快捷方式启动时它直连 `oauth2.googleapis.com`，报 `dial tcp ... connectex`，模型加载失败 |
| QUIC / WebRTC | 走 UDP/443 | UDP 不经 HTTP 代理，会带着真实 IP 直连，这是最常见的「地区泄露」路径 |
| 任务栏固定项 / 开始菜单 | 直接指向 `Antigravity.exe` | 完全绕过任何代理设置 |

所以「在系统里设了代理」并不等于「Antigravity 走代理」。本项目把这几条一次堵住。

## 三道闸

1. **启动前闸门**（`src\ProxyGate.ps1`）
   - 探测 `127.0.0.1:7890` 是否在监听；
   - `curl -x` 取 `https://www.gstatic.com/generate_204`，必须返回 `204`；
   - 分别取「经代理」和「直连」的出口 IP，两者相同（或拿不到代理 IP）就拦下。
   - 直连 IP 用三个端点依次试（`ip.3322.net` → `members.3322.org` → `api.ipify.org`），国内裸连 ipify 经常超时，多端点才测得准。
   - 任何一步失败 → 弹窗说明原因，**程序不会启动**。

2. **带着代理启动**
   - 清掉环境里可能残留的 `ELECTRON_RUN_AS_NODE`（带着它 Electron 会退化成 node 秒退）；
   - 设 `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY`（含小写）+ `NO_PROXY`，让 Go 语言服务器走代理；
   - Chromium 参数：`--proxy-server`、`--disable-quic`、`--force-webrtc-ip-handling-policy=disable_non_proxied_udp`、`--dns-prefetch-disable`、`--no-pings`。

3. **启动后复核**
   - 20 秒内轮询整个进程树（含 `language_server.exe`）是否连上了代理端口；
   - 再查这些进程有没有**非回环的 Established 连接**或 UDP 端点 —— 有就记 `LEAK` 并弹窗。

可选的第 4 道：**系统防火墙兜底**（`src\Firewall.ps1`）
为安装目录下每个 `.exe` 建「出站阻止」规则。Windows 防火墙不过滤回环，所以 `127.0.0.1:7890` 照常可用，但任何想直连外网的进程都会被丢掉。

## 原生启动器（v1.1 新增）

v1.0 的快捷方式指向 `powershell.exe`，双击时会闪一下黑框，而且任务栏上「固定的图标」和「运行中的窗口」是两个按钮。v1.1 增加了 C# 原生启动器 `launcher\`：

- **无黑框**：`/target:winexe` 编译，启动闸门时 `-WindowStyle Hidden`；
- **单任务栏图标**：启动器把 Antigravity 主窗口的 `AppUserModelID` 改写成启动器自己的 exe 路径（这正是 Windows 给未打包应用固定项的身份），于是固定项和运行窗口合并成一个图标；
- **不常驻**：内置 125 秒看门狗（`PROXYGATE_WATCHDOG_MS` 可覆盖），绑定完窗口就退出，绝不留后台进程；
- **配置在 ini 里**：`%LOCALAPPDATA%\ProxyGate\antigravity-proxy.ini`

```ini
gate=<安装目录>\ProxyGate.ps1
app=antigravity
port=7890
exe=C:\Users\<你>\AppData\Local\Programs\antigravity\Antigravity.exe
extra=
aumid=auto          ; auto = 用启动器自身路径做任务栏身份
allowtun=1          ; 1 = 允许 TUN 模式（见下）
```

用法：

```powershell
& "$env:LOCALAPPDATA\ProxyGate\Antigravity Proxy.exe"            # 正常启动
& "$env:LOCALAPPDATA\ProxyGate\Antigravity Proxy.exe" --check    # 只跑闸门，结果写 check-last.txt
& "$env:LOCALAPPDATA\ProxyGate\Antigravity Proxy.exe" --apply-aumid   # 手动把已开窗口绑到固定项
```

> 不想用原生启动器也能退回 PowerShell 版本：`install.ps1 -NoLauncher`。

## TUN 模式

如果你用的是 Clash Verge / mihomo / sing-box / FlClash 的 **TUN 模式**，所有流量（包括「直连」）都被虚拟网卡接管，出口 IP 比较就失去意义。此时加 `-AllowTun`（启动器里就是 `allowtun=1`，默认开启）：

- 要求存在 TUN 虚拟网卡（按 `Tunnel|TAP|WinTun|WireGuard|Meta|Mihomo|Clash|sing-box|utun` 匹配）**且默认路由在它上面**；
- 启动后不再要求「连到代理端口」，改成「有任何非回环出站连接」即通过；
- 泄漏检测改为逐条用 `Find-NetRoute` 查出口网卡，只有从**别的网卡**出去的才算泄漏。

## 快速开始

```powershell
git clone https://github.com/tangq5q7kip4478-cloud/antigravity-proxy-guard.git
cd antigravity-proxy-guard

# 基础安装：复制到 %LOCALAPPDATA%\ProxyGate + 建「Antigravity (Proxy)」快捷方式
powershell -ExecutionPolicy Bypass -File install.ps1

# 推荐：同时接管原来的 Antigravity 快捷方式，并加防火墙兜底（会弹 UAC）
powershell -ExecutionPolicy Bypass -File install.ps1 -ReplaceExisting -EnableFirewall
```

装好后一律用 **Antigravity (Proxy)** 打开。代理没开时会看到：

> ProxyGate 已阻止启动 —— 端口 127.0.0.1:7890 上没有程序在监听。

随时自检（不启动程序，只打印结果）：

```powershell
& "$env:LOCALAPPDATA\ProxyGate\Antigravity Proxy.exe" --check
Get-Content "$env:LOCALAPPDATA\ProxyGate\check-last.txt"
# PASS  exit=203.0.113.7  direct=198.51.100.9  proxy=http://127.0.0.1:7890  mode=http
```

### 参数

| 参数 | 默认 | 说明 |
| --- | --- | --- |
| `-ProxyPort` | `7890` | 本地代理端口（Clash / mihomo / FlClash 的 mixed-port） |
| `-ProxyHost` | `127.0.0.1` | 代理地址 |
| `-ExePath` | 自动探测 | `Antigravity.exe` 路径 |
| `-EnableFirewall` | 关 | 加防火墙出站阻止规则 |
| `-ReplaceExisting` | 关 | 备份并接管桌面/开始菜单/任务栏里的 `Antigravity.lnk` |
| `-AllowTun` | 开 | 允许 TUN 模式（`-AllowTun:$false` 可关） |
| `-NoLauncher` | 关 | 不用原生启动器，快捷方式退回 `powershell.exe` |
| `-NonInteractive` | 关 | 不弹框（计划任务 / CI 用），结果只写日志 |
| `-CheckOnly` | — | 只做闸门检查 |
| `-ExtraArgs` | 空 | 追加 Chromium 参数 |

### 卸载

```powershell
powershell -ExecutionPolicy Bypass -File uninstall.ps1
```

会删快捷方式、还原 `.lnk.bak-proxygate` 备份、撤掉防火墙规则、删除 `%LOCALAPPDATA%\ProxyGate`。Antigravity 本体不受影响。

## 为什么不做成「Antigravity 插件」

很多人第一反应是「能不能做成插件直接装」。**不能**，至少在公开渠道做不到，原因已在 Antigravity 0.9.x（`Antigravity.exe` FileVersion 2.35.x）上实测：

- `resources\app.asar`（6.7 MB）里 **没有** VS Code 扩展宿主的任何痕迹：`extensionHost`、`acquireVsCodeApi`、`vscode.commands`、`registerCommand`、`extensionsGallery`、`vsix`、`Install from VSIX`、`extensions.json` 全部 **0 命中**；安装目录里也没有 `resources\app`、没有 `code`/`code.cmd` CLI，`%USERPROFILE%\.antigravity\extensions` 不存在。
- 它自己的「插件」体系在 Go 语言服务器里（`plugin.json`、`marketplace`、`assets/shared/plugins/...`），资产打包在 `language_server.exe`（208 MB）内部，**没有公开的 manifest schema，也没有本地样例**，照着猜写出来的 `plugin.json` 装不上。
- 即使装上了，插件也运行在语言服务器沙箱里，改不了「进程怎么被启动」——而本项目的核心恰恰是**启动前拦下**。闸门必须站在 Antigravity 外面，这是架构决定的，不是实现偷懒。

所以本项目是一个独立的小工具 + 一键安装脚本 + 原生启动器，可审计、可卸载、无后台常驻进程。

## 已知限制

- 仅 Windows（PowerShell 5.1+，用到 `Get-NetTCPConnection` / `New-NetFirewallRule`）；原生启动器需要 .NET Framework 4.x（Windows 10/11 自带）。
- 只覆盖通过本启动器/快捷方式的启动路径；如果你从别的 IDE 插件、命令行或系统服务里拉起 Antigravity，闸门管不到 —— 这种情况请配合 `-EnableFirewall`。
- 防火墙规则会一并挡住 Antigravity 的自动更新（更新走 `antigravity-updater`）；需要更新时先 `Firewall.ps1 -Revert`，更新完再加回来。
- 闸门检查依赖 `curl.exe`（Windows 10 1803+ 自带）。
- 非 TUN 模式下，代理出口 IP 与直连 IP 相同会被判定为「没走代理」而拒绝启动 —— 这是有意的，宁可打不开也不要裸奔；TUN 模式请用 `-AllowTun`。
- 任务栏固定项如果在安装**之前**就固定过，取消固定再重新固定一次，图标才会合并。

## 实测数据（Windows 11 + FlClash 0.9.3 + 新加坡 Hysteria2）

| 项目 | 结果 |
| --- | --- |
| 闸门 | `PASS exit=163.128.99.190 direct=117.175.246.221 mode=http` |
| `language_server.exe` → 代理 | 13–21 条 Established 连接指向 `127.0.0.1:7890` |
| 非回环连接（60 秒采样） | **0** |
| UDP 端点 | **0** |
| 防火墙规则生效后 | 代理照常可用，直连全部失败 |
| 原生启动器 | 启动后 3 秒绑定窗口，`readback` 与固定项一致；125 秒看门狗兜底退出 |

## 目录

```
antigravity-proxy-guard/
├─ install.ps1              # 一键安装
├─ uninstall.ps1            # 一键卸载
├─ src/
│  ├─ ProxyGate.ps1         # 闸门 + 启动 + 复核
│  └─ Firewall.ps1          # 防火墙兜底（可 -Revert）
├─ launcher/
│  ├─ Program.cs            # 原生启动器（任务栏身份绑定 + 看门狗）
│  ├─ build.ps1             # 用系统自带 csc 编译，抽 Antigravity 图标
│  └─ dist/                 # 产物：Antigravity Proxy.exe + antigravity.ico
└─ docs/how-it-works.md     # 原理与排查
```

## License

MIT

---

### English summary

`antigravity-proxy-guard` makes Antigravity start **only** when a working local HTTP proxy exists, forces both its Chromium UI and its Go `language_server.exe` through that proxy (env vars + flags, QUIC/WebRTC disabled), and reports any non-loopback connection as a leak. An optional Windows Firewall backstop blocks every executable of the installation from reaching the Internet directly while leaving loopback untouched.

Version 1.1 adds a native WinExe launcher: no console flash, one taskbar icon (the launcher rewrites the window's `AppUserModelID` to its own path so it merges with the pinned shortcut), a 125 s watchdog so it never lingers, and TUN-mode support (`allowtun=1`) for Clash/mihomo/sing-box users where a direct probe is meaningless.

It is intentionally *not* a plugin: Antigravity has no VS Code extension host and its own plugin manifest format is undocumented, and — more importantly — a plugin cannot intercept process startup, which is exactly where the guard has to live.

Install: `powershell -ExecutionPolicy Bypass -File install.ps1 -ReplaceExisting -EnableFirewall`.