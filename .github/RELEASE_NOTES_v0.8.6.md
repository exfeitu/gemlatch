# GemLatch v0.8.6

## Windows 便携版

从旧版本首次迁移仍需要一次维护窗口。安装前备份程序和配置，停止旧网关和隧道。升级后用托盘启动网关，即可为后续兼容版本保留监听端口。Desktop Commander Remote 可独立运行。

- 更新默认仍需手动确认。希望后台自动安装时，在“托盘设置”开启“空闲时自动热更新”。保留本机工作区、多目录授权、密钥、家里电脑入口及扩展服务。
- 网关忙时保留已下载的版本，开启自动检查时一小时后重试。启动失败、就绪检查或权限核对失败时回退到旧版本。切换时请求可能短暂等待。
- GitHub API 配额耗尽时，改用同仓库正式发布页，校验 ZIP、SHA-256 清单和对应附件摘要。使用系统代理，无需提供 GitHub 令牌。

热更新适用于普通网关的有限长度请求和响应。委派、Web Lead、直接运行的旧网关仍按停机方式升级。常驻入口本身在下次重启时更新。详细限制及手动修复方法见包内 scripts/tray/README.md。

## Windows upgrade notes

Plan one maintenance window to migrate from older versions. Start the portable gateway from the tray afterwards. Subsequent compatible releases can switch workers behind the existing listener after the gateway becomes idle. Automatic installation is opt-in. Activation failure restores the previous version. GitHub API rate limits can fall back to release asset digests and the checksum manifest on the same repository.
