# Changelog

## 1.1.0 — 2026-11-27

原生启动器 + TUN 模式。

- 新增 `launcher\`（C# / WinExe）：双击不再闪 PowerShell 黑框；启动器把 Antigravity 主窗口的 `AppUserModelID` 改写成自己的 exe 路径，任务栏固定项与运行窗口合并成一个图标；125 秒看门狗保证它不常驻；`--check` / `--apply-aumid` 两个子命令。
  - 与某些第三方实现的差异：**不做 UIA 任务栏探测**。未打包应用固定项的身份本来就是「目标 exe 全路径」，直接用启动器自身路径即可，省掉三个辅助 exe，也不会因为任务栏自动隐藏而卡住。
- 新增 `launcher\build.ps1`：用系统自带 `csc`（.NET Framework 4.x）编译，图标按 256/64/48/32/16 px 从已安装的 `Antigravity.exe` 抽取，`/codepage:65001` 保证中文源码正确。
- `ProxyGate.ps1`：新增 `-AllowTun`，支持 TUN 模式（判断 TUN 网卡 + 默认路由，泄漏检测改用 `Find-NetRoute` 查出口网卡）；直连 IP 探测改为三端点轮询（`ip.3322.net` → `members.3322.org` → `ipify`），国内裸连 ipify 常超时；`PASS` 行追加 `mode=http` / `tun=<网卡>`。
- `install.ps1`：改为部署原生启动器并生成 `antigravity-proxy.ini`；新增 `-AllowTun`、`-NoLauncher`；安装末尾自动跑一次 `--check` 并把结果打印出来；`-ReplaceExisting` 现在也会处理任务栏固定项，且跳过已经是闸门版的快捷方式。
- `uninstall.ps1`：`Is-Ours` 除参数外也检查快捷方式的目标路径，避免误删/误还原。
- 所有用户可见文案统一为中文（与 README 一致）。
- 修复：`$args` 是 PowerShell 自动变量，快捷方式参数改用 `$lnkArgs`。

## 1.0.0 — 2026-11-26

首个公开版本。

- `ProxyGate.ps1`：启动前三重检查（端口 / HTTP 204 / 出口 IP 对比），失败即拦下不启动。
- 代理注入：`HTTP_PROXY`/`HTTPS_PROXY`/`ALL_PROXY`（含小写）+ `NO_PROXY`，覆盖只认环境变量的 Go `language_server.exe`；Chromium 侧加 `--disable-quic`、`--force-webrtc-ip-handling-policy=disable_non_proxied_udp` 等参数。
- 启动后复核：20 秒内检测代理连接数，并扫描非回环 Established 连接与 UDP 端点，命中即 `LEAK` 报警。
- `Firewall.ps1`：为安装目录下所有 `.exe` 添加出站阻止规则（利用 WFP 不过滤回环的特性，代理照常可用），支持 `-Revert`，自动提权。
- `install.ps1` / `uninstall.ps1`：复制文件、创建快捷方式、可选接管原有快捷方式（带 `.bak-proxygate` 备份）、可选防火墙、完整还原。
- 自动探测 Antigravity 安装路径（常见目录 + 注册表卸载项）。
- 文档：`README.md`、`docs/how-it-works.md`（含「为什么做不成 Antigravity 插件」的实测依据）。