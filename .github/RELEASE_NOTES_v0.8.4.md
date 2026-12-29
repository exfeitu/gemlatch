# GemLatch v0.8.4

## 简体中文

本版本合并上游 [DicSeek/gemlatch v0.8.3](https://github.com/DicSeek/gemlatch/releases/tag/v0.8.3)（及 v0.8.2）的 Gemini Web 兼容性与稳定性修复，并进一步增强 Windows 托盘与便携版更新体验：

- **上游核心合并（v0.8.2 / v0.8.3）**：
  - 修复 Gemini Web Lexical 编辑器内已选 `@应用名` 误报 `stage=chip_not_confirmed`（#68、#69）。
  - 修复访客页存在输入框时 `gemlatch doctor` 登录检查误报（#65）。
  - 新增统一脱敏 DOM 错误落盘模块（`src/error_log.rs`），并支持精简 Worker MCP schema 与卡住的 `Neon Connecting` 轮次自动恢复（#55）。
- **Windows 托盘增强**：
  - 新增可选、配置驱动的扩展服务与工具面板（`Companions`），默认关闭。用户可在本机 `scripts/tray/config.json` 中按需接入本地 HTTP/TCP 服务探活（如 FileBrowser、HAPI）、计划任务/脚本触发、最新日志查看与常用目录入口，模板见 `examples/tray-companions.example.json`。
  - 新增本次会话的守护开关（网关与隧道 / Remote 分别退避），支持 Windows 休眠唤醒后主动复查并过滤短暂网络抖动与重复提醒。
  - 托盘更新菜单显示当前版本、已缓存版本和失败分类，安装前重新核验来源与摘要。

## English

Merges upstream [DicSeek/gemlatch v0.8.3](https://github.com/DicSeek/gemlatch/releases/tag/v0.8.3) (and v0.8.2) Gemini Web fixes while enhancing the Windows tray and portable updater:

- **Upstream v0.8.2 / v0.8.3**: Lexical `@mention` confirmation fix (#68, #69), guest-page `doctor` login check fix (#65), unified redacted DOM error logging (`src/error_log.rs`), and worker schema slimming with wedged `Neon Connecting` recovery (#55).
- **Windows tray**: Adds an opt-in, config-driven `Companions` extension panel (disabled by default; sample in `examples/tray-companions.example.json`) for local `127.0.0.1` HTTP/TCP service probes, scheduled task / `.ps1` triggers, log viewers, and folder shortcuts; adds per-session guard toggles, sleep/resume recovery, and clearer verified-update diagnostics.

Verify archives against `SHA256SUMS.txt` before extracting. Existing local `allowlist.toml`, `secret.key`, `ngrok-local.yml`, and `scripts/tray/config.json` are preserved across upgrades.
