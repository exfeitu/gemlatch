# GemLatch v0.8.5

本次仅提供手动构建并验证的 Windows x64 安装包和 SHA-256 校验清单。GitHub Actions 未能运行，本次不含 Linux、macOS 二进制包或 GitHub 构建证明。

Windows x64 only. This archive was built and tested manually. GitHub Actions was unavailable, so there are no Linux or macOS binaries or GitHub build attestations for this release.

## Windows 托盘

- 新增可选的「家里电脑」菜单。第一层显示指定 Tailscale 设备是否可达。展开后可分别查看并打开 FileBrowser、HAPI、VS Code 远程开发、SSH 终端和三个共享盘。
- 网页状态检查 HTTPS 页面和应用标识。SSH 验证免密登录。VS Code 的「环境就绪」表示本机工具、SSH 登录和远端目录通过检查。共享盘逐个检查映射和根目录。
- 在本机 `scripts/tray/config.json` 配置 `HomeComputer` 才会启用此功能。配置方法见包内 `scripts/tray/README.md`。内置更新器保留配置，并在已配置该菜单时拒绝缺少相应支持的安装包。
- 从 v0.8.3 升级还将获得可选的 Companions 菜单、休眠恢复和更新状态改进，以及 Gemini Web 已选应用识别等修复。

## Upgrading

The optional home PC menu checks a pinned Tailscale peer and shows separate results for the web apps, SSH login, VS Code prerequisites and mapped drives. See `scripts/tray/README.md` for local setup. The Windows updater preserves local settings and checks compatibility with configured home shortcuts.

Verify downloads against `SHA256SUMS.txt`. To upgrade manually, extract into a new directory and keep your private configuration and credentials out of source control.
