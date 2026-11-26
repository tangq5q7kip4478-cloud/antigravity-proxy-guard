# Changelog

## 1.0.0 — 2026-11-26

首个公开版本。

- `ProxyGate.ps1`：启动前三重检查（端口 / HTTP 204 / 出口 IP 对比），失败即拦下不启动。
- 代理注入：`HTTP_PROXY`/`HTTPS_PROXY`/`ALL_PROXY`（含小写）+ `NO_PROXY`，覆盖只认环境变量的 Go `language_server.exe`；Chromium 侧加 `--disable-quic`、`--force-webrtc-ip-handling-policy=disable_non_proxied_udp` 等参数。
- 启动后复核：20 秒内检测代理连接数，并扫描非回环 Established 连接与 UDP 端点，命中即 `LEAK` 报警。
- `Firewall.ps1`：为安装目录下所有 `.exe` 添加出站阻止规则（利用 WFP 不过滤回环的特性，代理照常可用），支持 `-Revert`，自动提权。
- `install.ps1` / `uninstall.ps1`：复制文件、创建快捷方式、可选接管原有快捷方式（带 `.bak-proxygate` 备份）、可选防火墙、完整还原。
- 自动探测 Antigravity 安装路径（常见目录 + 注册表卸载项）。
- 文档：`README.md`、`docs/how-it-works.md`（含「为什么做不成 Antigravity 插件」的实测依据）。