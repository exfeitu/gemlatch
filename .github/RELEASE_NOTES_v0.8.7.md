# GemLatch v0.8.7

## Windows 登录启动

在“托盘设置”中开启“登录时启动托盘”。如果当前安装还没有登录任务，GemLatch 会为当前用户创建一个。关闭后保留任务，再次开启会复用它。

- 任务按当前安装路径静默启动，使用普通权限和普通优先级，允许笔记本使用电池时运行。
- 托盘在后台核对任务状态，遇到同名或重复任务会提示冲突，不覆盖其他任务。
- 这个开关仅控制托盘。网关和 ngrok 仍按 `AutoStart` 启动，Remote 仍按 `DesktopCommanderAutoStart` 启动。

## 升级

已使用 0.8.6 热更新入口的普通网关可在空闲时切换。自动安装需打开“空闲时自动热更新”。首次从 0.8.5 或更早版本迁移仍需安排一次网关和隧道停机。升级保留本机工作区、密钥、授权和家里电脑入口。

## Windows logon startup

Enable startup from the tray settings to create a per-user logon task. Turning it off disables the task without deleting it. The tray verifies changes in the background and leaves other tasks and service preferences intact. Compatible 0.8.6 gateways can switch workers while idle.
