# GemLatch v0.8.3

## Windows 托盘与通知

- Windows 11 通知使用 GemLatch 名称和 20B 极光飞矢图标。托盘、预览和通知共用 SVG 图源。连接异常用文字说明，通知中隐藏私密地址。
- 启用自动守护时，托盘连续两次确认进程缺失后才尝试恢复。ngrok 和网关可分别恢复，Remote 独立管理。短暂断网时保留仍在运行的进程，连续失败时延长重试间隔。
- Windows 便携版优先使用明确选择和已保存的工作区。首次未配置时默认使用实际程序目录，请完整解压到独立可写的文件夹。配置失效或默认目录不安全时会停止启动。原有多目录授权继续生效。

## 首次升级

旧版不含更新器。请先备份安装目录，核对 `SHA256SUMS.txt`，将新版解压到单独目录。等服务空闲后，按[首次迁移步骤](https://github.com/exfeitu/gemlatch/blob/v0.8.3/scripts/tray/README.md#从没有更新器的旧版过渡)从新版运行更新脚本，目标选择原安装目录，版本标签填 `v0.8.3`。保留本机配置、授权和密钥。

新版 Windows 托盘默认通过系统代理设置检查并下载本仓库的正式更新，安装前需手动确认。可用 `AutoCheckUpdates` 关闭自动检查。安装时会校验来源、版本和摘要，失败后回滚。

## Windows upgrade notes

The tray now uses GemLatch branding for Windows notifications, recovers missing services independently, and checks stable releases through the system proxy settings. On first use, extract to a dedicated writable directory. Saved workspace selections take precedence. For older versions, back up your installation and use the updater from a separately extracted, verified copy of v0.8.3 after stopping the gateway and tunnel and exiting the old tray.
