# 它是怎么工作的

## 1. 为什么「设了系统代理」还会直连

Antigravity 由两类进程组成，它们的代理规则完全不同：

```
Antigravity.exe            (Electron / Chromium 壳)
 ├─ 渲染进程 / GPU / utility   → 认 --proxy-server
 └─ resources\bin\language_server.exe  (Go, 208 MB)
        ├─ 认证、模型加载、补全   → 只认 HTTP_PROXY / HTTPS_PROXY / ALL_PROXY
        └─ 遥测、日志上传        → 同上
resources\elevate.exe      (提权辅助)
```

`language_server.exe` 承担了几乎全部「联网才有用」的工作（`loadCodeAssist`、`streamGenerateContent`、OAuth 换取 token）。它不会读 Chromium 的 `--proxy-server`，也不会读 Windows 的「系统代理」设置 —— 它是 Go 的 `http.ProxyFromEnvironment`，只认环境变量。

没设环境变量时的典型错误：

```
Post "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist":
Post "https://oauth2.googleapis.com/token":
dial tcp 74.125.135.95:443: connectex: A connection attempt failed
because the connected party did not properly respond after a period of time...
```

界面能开，但模型列表空白 / 一直转圈 —— 就是这一条。

## 2. QUIC 与 WebRTC：HTTP 代理管不到的 UDP

Chromium 默认会尝试 QUIC（HTTP/3，UDP/443）。HTTP 代理只能转发 TCP CONNECT，于是 QUIC 请求要么失败回退，要么直接以 UDP 出网。WebRTC 的 STUN 同理。

所以闸门额外加了：

- `--disable-quic` —— 强制走 TCP；
- `--force-webrtc-ip-handling-policy=disable_non_proxied_udp` —— WebRTC 不许用未走代理的 UDP；
- `--dns-prefetch-disable`、`--no-pings` —— 减少 DNS / ICMP 侧信道。

## 3. 三道闸的顺序

```
启动快捷方式
   │
   ├─ 1. TCP 探测 127.0.0.1:7890 (800ms)          失败 → 弹窗，不启动
   ├─ 2. curl -x 代理 GET generate_204 == 204     失败 → 弹窗，不启动
   ├─ 3. 代理出口 IP != 直连出口 IP                相同 → 弹窗，不启动
   │
   ├─ 清 ELECTRON_RUN_AS_NODE
   ├─ 设 HTTP(S)_PROXY / ALL_PROXY / NO_PROXY
   ├─ Start-Process Antigravity.exe --proxy-server=... --disable-quic ...
   │
   └─ 4. 20s 内轮询进程树 → 是否连上 7890
      5. 查非回环 Established + UDP 端点 → LEAK 报警
```

`ELECTRON_RUN_AS_NODE` 这一条是踩出来的坑：某些工具链（包括本项目的作者环境）会把它留在进程环境里，此时 Electron 应用会以 node 模式运行，无参数直接秒退、`--remote-debugging-port=0` 报 `bad option`。闸门在启动前无条件清掉它。

## 4. 防火墙兜底为什么不会挡住代理

Windows Filtering Platform（WFP）默认**不处理回环流量**。规则写成「对该 exe 阻止所有出站到 Internet」，`127.0.0.1:7890` 的 TCP 连接不受影响，而任何直连公网的尝试（包括 UDP/443 的 QUIC、WebRTC、忽略环境变量的第三方库）都会被静默丢弃。

这也是为什么它适合做「最后一道保险」：不依赖应用是否配合。

代价：Antigravity 的自动更新也会被挡。需要更新时：

```powershell
powershell -ExecutionPolicy Bypass -File src\Firewall.ps1 -Revert
# 更新完再执行（不带 -Revert）
```

## 5. 排查

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 弹窗「端口 7890 上没有程序在监听」 | FlClash 没运行 / 端口不是 7890 | 打开 FlClash，或改 ini 里的 `port=` |
| 弹窗「经它发 HTTP 请求失败」 | 节点挂了 / 订阅过期 / 选了 DIRECT | 在 FlClash 里换节点 |
| 弹窗「代理出口 IP 与直连出口 IP 相同」 | 规则把目标走了直连 | 检查 FlClash 规则与「系统代理」开关；TUN 模式请确认 `allowtun=1` |
| 能启动但模型列表空 | 环境变量没生效（被别的启动器覆盖） | 必须从「Antigravity (Proxy)」启动 |
| 弹窗「检测到绕过代理的直连」 | 有进程无视代理直连 | 开 `-EnableFirewall`，或看 `%LOCALAPPDATA%\ProxyGate\proxylog.txt` 里的目标地址 |
| 双击快捷方式闪一下没了 | 被策略阻止执行 | 用 `powershell -ExecutionPolicy Bypass -File ...` 手动跑，看报错 |
| 任务栏出现两个图标 | 固定项是在安装前固定的 | 取消固定，再用新的「Antigravity (Proxy)」重新固定 |

日志：`%LOCALAPPDATA%\ProxyGate\proxylog.txt`，每行形如

```
2026-11-27 19:04:07  [antigravity] PASS  proxy-ok  exit=163.128.99.190  direct=117.175.246.221  mode=http
2026-11-27 19:04:08  [antigravity] LAUNCH pid=12345 exe=C:\...\Antigravity.exe
2026-11-27 19:04:14  [antigravity] VERIFY ok  connections-to-proxy=13
2026-11-27 19:04:15  [antigravity] VERIFY ok  no direct connection
```

启动器自己的日志在旁边：`%LOCALAPPDATA%\ProxyGate\aumid-log.txt`。

## 6. 原生启动器与任务栏身份

v1.0 用 `powershell.exe` 当快捷方式目标，问题是双击闪黑框、任务栏两个图标。v1.1 换成 `launcher\Program.cs` 编译出的 WinExe 启动器：

1. 读同目录的 `antigravity-proxy.ini`（没有就用默认值）；
2. 以隐藏窗口调用 `ProxyGate.ps1`（参数 `-App antigravity -ProxyPort <port> [-AllowTun] -ExePath <exe>`）；
3. 闸门通过后 Antigravity 才会出现窗口，启动器在 120 秒内每秒扫一次新窗口，把它的 `PKEY_AppUserModel_ID`（`{9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3}`, pid 5）设成**启动器自己的 exe 全路径**；
4. 读到同样的值（`readback=`）才算成功，绑上后 20 秒没新窗口就退出；
5. 独立看门狗线程 125 秒兜底 `Environment.Exit(0)`，保证绝不常驻。

为什么是「启动器自己的路径」：Windows 给未打包应用的固定项身份就是**快捷方式目标 exe 的完整路径**。窗口带同一个字符串，任务栏就把固定项与运行窗口合并成一个按钮。某些实现用 UI Automation 去任务栏按钮里反查这个字符串，任务栏自动隐藏时 UIA 调用会阻塞，启动器因此退不出去——本实现不需要那一步。

副作用：如果 Antigravity 自己被别的入口拉起来（不在启动器下），窗口的 AUMID 就不同，任务栏仍会显示两个图标。这正是我们想暴露的——说明它是绕过闸门启动的。

## 7. TUN 模式

TUN 模式下所有流量（含「直连」）都被虚拟网卡接管，`直连 IP` 与 `代理出口 IP` 相等是**正常现象**，此时 v1.0 的比较逻辑会误判为「没走代理」。v1.1 加 `-AllowTun`：

- 相等时先找 TUN 网卡：`Get-NetAdapter` 里 `Status=Up` 且 `InterfaceDescription` 匹配 `Tunnel|TAP|WinTun|WireGuard|Meta|Mihomo|Clash|sing-box|singbox|utun`；
- 再查默认路由是否在该网卡上（`Get-NetRoute -DestinationPrefix 0.0.0.0/0`）；
- 两者都满足才放行，日志写 `PASS tun-mode exit=... adapter=...`；
- 启动后的复核改成「进程树里有任何非回环出站连接即通过」（不再要求连到代理端口）；
- 泄漏检测逐条 `Find-NetRoute -RemoteIPAddress` 查出口网卡，只有走**别的网卡**的才算泄漏。

没开 TUN 却传了 `-AllowTun` 也不会放松标准：IP 相等时会因为「找不到 TUN 网卡」或「默认路由不在它上面」而拒绝启动。