# GemLatch v0.8.2

## Windows 与网关

合并 [DicSeek/gemlatch v0.8.1](https://github.com/DicSeek/gemlatch/releases/tag/v0.8.1) 和本分支 v0.6.2 的改动。保留代码上下文、并发委派、Web Lead、任务恢复、20B 托盘图标和 Desktop Commander Remote 独立控制。委派和 Web Lead 仍须显式开启。

- 在 allowlist.toml 顶层配置可选的 `extra_write_roots`。快照恢复重新检查授权，工作树隔离和只读限制继续生效。
- Windows 启动脚本支持专用 ngrok 配置、直连和自动记录域名，默认关闭流量检查，隐藏私密地址并避免写入剪贴板。
- 修正并发委派时冷却时间超过请求等待上限的处理，并对额外授权目录执行跨目录写入和回滚测试。
- Windows 包包含[托盘入口](https://github.com/exfeitu/gemlatch/blob/v0.8.2/scripts/tray/README.md)。升级时保留原有 allowlist、密钥、ngrok-local.yml、.runtime、托盘配置和工作区。请勿将本机配置上传或公开分享。

## Gateway and Windows integration

This release combines upstream v0.8.1 with the fork's scoped writable roots, tray, tunnel and Remote controls. See [setup](https://github.com/exfeitu/gemlatch/blob/v0.8.2/docs/setup.md) before upgrading. Preserve local settings and credentials.
