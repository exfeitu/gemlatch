# GemLatch Windows 托盘

## 安全预览

在仓库根目录使用 Windows PowerShell 5.1。需要系统自带的 .NET Framework 4.x 编译器和 Windows Forms。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tray\build-preview.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tray\test-tray.ps1
```

预览程序在 `.runtime\tray-review\GemLatch-Preview.exe`。它使用独立的模拟状态，没有服务控制、计划任务、剪贴板或网络代码。单击左键或右键打开菜单。预览中双击仅显示提示。选择“预览 · 切换模拟状态”循环查看在线、关闭、启动、仅本地、网关无响应、Remote 连接待确认、隧道断开。退出时选择“退出托盘”。

构建会在同目录输出实际 Windows Forms 控件的位图。菜单位图使用与交互菜单相同的圆角及阴影，在中性底色上离屏合成。文件名中的 96、120、144、192 分别对应 100%、125%、150%、200% 逻辑缩放。下面的命令读取配置、本机健康接口、进程和连接信息，另存以 `current-` 开头的脱敏截图。输出目录须已存在。此模式在启动服务、创建托盘、查询计划任务和进入自动守护前退出。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tray\gemlatch-tray.ps1 -CaptureDirectory "$PWD\.runtime\tray-review"
```

## 正常运行

解压 Windows 发布包后，在解压目录用普通用户身份启动托盘。首次运行从随附的 20B 极光飞矢 SVG 生成图标，目录需可写。托盘不需要注册计划任务。

```powershell
powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File .\scripts\tray\gemlatch-tray.ps1
```

原有入口为 `gemlatch-tray.ps1`，与 `TrayMenu.cs`、`probe.ps1`、`render-icons.ps1`、`notifications.ps1` 放在一起。实际启动会按现有 `config.json` 执行自动守护。保留本机配置，尤其是 `RepoRoot`、`Workspace`、端口、`AutoStart` 和 `DesktopCommanderAutoStart`。首次运行未配置时，两个自动启动选项均为关闭。启动服务前请检查工作区和授权范围，已有配置的选项保持原值。主题单独保存在 `appearance.txt`，默认跟随系统。登录启动只切换已有计划任务。

- 网关检查设定端口的 `/health`。隧道检查 ngrok 本地会话及指向此端口的 HTTPS 映射。两者由原有启动和停止脚本一起管理。托盘左键单击在系统双击判定时间结束后打开菜单，右键立即打开相同菜单。双击时只执行原有动作，隧道在线时打开 ngrok 本地面板，其他情况打开项目目录。
- Remote 独立启停。进程数包含 npx、启动器和工作进程。子进程的 `--desktop-commander-threadpool-launcher-pid` 与系统记录的父进程一致时，托盘只检查该子进程。本次启动后的设备日志显示就绪或在线心跳，且该进程有活动的非回环 TCP 连接时，显示已连接。存在多个独立工作进程、仅有旧日志或信息不足时，显示连接待确认。这些都是本机信号，未主动调用外部服务。
- 开启菜单时异步刷新，运行中按 `PollMs` 轮询。启停时加快刷新，用户手动停止后暂停相应服务的自动拉起。菜单前三行只读，圆点及右侧文字显示实际状态。网关与隧道一起启停，Remote 独立启停。重启操作在“重启服务”子菜单。方向键上下移动，向右展开子菜单，Esc 返回或取消确认。
- 复制私密地址需要网关健康、ngrok 会话在线、映射匹配，且本地地址与映射同源。完整地址仅在用户点击复制时写入剪贴板。日志菜单生成最近 500 行内可辨认的脱敏事件摘要。原始日志可能含敏感信息，请勿直接分享。

## Win11 通知和图标

托盘、预览程序和通知共用 `gemlatch.svg` 的 20B 极光飞矢。托盘保留 12 种双服务状态。通知栏顶部的发送方和正文使用全彩应用图标，状态变化通过文字表达。 `render-icons.ps1` 根据系统深浅主题、图源和渲染器版本管理 `.icons` 缓存。修改图源后重新启动托盘即可，缓存缺失或损坏时自动重建。

正式托盘以当前用户身份在 `HKCU\Software\Classes\AppUserModelId\GemLatch.Tray` 登记显示名称和本地 PNG，使用 Windows 原生通知。通知权限由 Windows 管理。注册或发送失败时记录简短日志，托盘继续监控。预览程序、截图模式和普通回归测试均不注册正式身份。已有的历史通知不会被修改。

在项目根目录运行 `powershell -NoProfile -File tests\notifications.ps1` 验证图标和通知内容。附加 `-WindowsIntegration` 会使用一次性测试身份静默投递通知，从 Windows 通知中心回读后清除测试记录与注册项。

## 工作区和授权

Windows 便携版请完整解压到独立、可写的普通文件夹。双击 `start.bat` 或 `start-delegate.bat` 后可以直接回车。首次没有配置时，主工作区是实际 `gemlatch.exe` 所在目录。快捷方式的“起始位置”、调用方的当前目录以及上一级目录都不会自动获得授权。临时解包、系统目录、用户主目录、盘符根等位置不适合作为默认工作区，遇到拒绝请移到专用文件夹或显式选择项目。托盘和启动脚本仍需可写的程序目录保存运行状态。

命令行指定的 `--root`、启动脚本的 `-Workspace` 或本次输入优先，随后读取 `GEMINI_MCP_WORKSPACE`、托盘 `config.json` 中的 `Workspace`、`.runtime/last-workspace.txt`。托盘启动服务时明确传入自己的工作区。保存的路径失效时请修正原配置。已有 `extra_read_roots`、`extra_write_roots` 继续按原策略生效。放在程序目录中的普通项目文件也在主授权范围内。网关对程序、启动脚本、授权文件、凭据、运行状态和更新缓存设置保护。单独开启的 shell、自定义命令和 Desktop Commander 有各自的权限边界。

## 自动恢复

`AutoStart` 管理网关和 ngrok，`DesktopCommanderAutoStart` 独立管理 Remote。连续两次检测到缺失才尝试恢复。保持健康的一端继续运行，连接中、断开或状态不明的活进程有时间自行重连。重试间隔依次为 15、30、60、120、240、900 秒，之后每 15 分钟一次。连续正常一分钟后清零。手动停止会暂停本次托盘会话的对应守护。自定义权限参数不匹配、端口被占用、进程身份不符时，需要检查原启动设置。自动恢复不会猜测授权，也不会杀掉占用端口的其他程序。Cloudflare Quick Tunnel 仍可通过原脚本手动启动。

## Windows 便携版更新

托盘启动约 25 秒后自动检查 `exfeitu/gemlatch` 的最新正式版，正常间隔 12 小时，失败后 1 小时重试。在托盘 `config.json` 加入布尔值 `"AutoCheckUpdates": false` 并重新加载即可关闭自动检查。手动入口在“托盘设置 → 检查更新”。版本接口、校验清单和安装包逐跳使用系统代理设置，不保存代理凭据或签名下载链接。

发现更高的三段数字版本后，验证 GitHub 资产大小、两个 SHA-256 摘要和清单条目，缓存到 `.runtime/updates`。请在空闲时手动停止网关与隧道，点击“安装”并确认。更新器会重新核对版本，逐文件原子替换程序和脚本，保留本地策略、配置、密钥、图标、运行记录以及第三方程序。成功后托盘重启，按需手动启动服务。更新不升级 Desktop Commander 或 ngrok。源代码检出目录请按源码流程维护。

文件替换失败时自动回滚。保留的旧程序在 `.runtime/updates/backup-*`。意外中断时下次托盘启动尝试恢复，也可以在服务已停止后执行 `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\update.ps1 -Action Repair`。包校验信任 GitHub 和该仓库的发布权限，没有额外的离线签名。

### 从没有更新器的旧版过渡

旧版不会主动获取更新器。只有在受信仓库已有包含更新器的更高正式版后，才能使用下面的首次迁移流程。先备份安装目录，下载并核验新 ZIP，单独解压。退出旧托盘，停止旧网关和隧道。在新解压目录运行以下命令，按提示输入旧目录和准确标签。完成后从原目录启动托盘。

```powershell
$old = Read-Host '原安装文件夹'
$tag = Read-Host '已核验的版本标签，带 v'
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\update.ps1 -Action Install -InstallRoot $old -ExpectedTag $tag
```
