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
| 弹窗「Nothing is listening」 | FlClash 没运行 / 端口不是 7890 | 打开 FlClash，或改 `-ProxyPort` |
| 弹窗「HTTP through it failed」 | 节点挂了 / 订阅过期 / 选了 DIRECT | 在 FlClash 里换节点 |
| 弹窗「exit IP equals direct」 | 规则把目标走了直连 | 检查 FlClash 规则与「系统代理」开关 |
| 能启动但模型列表空 | 环境变量没生效（被别的启动器覆盖） | 必须从 ProxyGate 快捷方式启动 |
| 弹窗「Traffic bypassing the proxy detected」 | 有进程无视代理直连 | 开 `-EnableFirewall`，或看 `%LOCALAPPDATA%\ProxyGate\proxylog.txt` 里的目标地址 |
| 双击快捷方式闪一下没了 | 被策略阻止执行 | 用 `powershell -ExecutionPolicy Bypass -File ...` 手动跑，看报错 |

日志：`%LOCALAPPDATA%\ProxyGate\proxylog.txt`，每行形如

```
2026-11-26 17:26:41  [antigravity] PASS  proxy-ok  exit=163.128.99.190  direct=182.150.122.66
2026-11-26 17:26:43  [antigravity] LAUNCH pid=12345 exe=C:\...\Antigravity.exe
2026-11-26 17:27:03  [antigravity] VERIFY ok  connections-to-proxy=20
2026-11-26 17:27:03  [antigravity] VERIFY ok  no direct connection
```