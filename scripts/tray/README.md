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

原有入口为 `gemlatch-tray.ps1`，与 `TrayMenu.cs`、`probe.ps1`、`render-icons.ps1`、`notifications.ps1` 放在一起。实际启动会按现有 `config.json` 执行自动守护。保留本机配置，尤其是 `RepoRoot`、`Workspace`、端口、`AutoStart` 和 `DesktopCommanderAutoStart`。首次运行未配置时，两个自动启动选项均为关闭。启动服务前请检查工作区和授权范围，已有配置的选项保持原值。主题单独保存在 `appearance.txt`，默认跟随系统。

### 登录时启动托盘

在新电脑上先手动运行一次托盘，选择“托盘设置 → 登录时启动托盘”。首次开启会为当前用户创建 `GemLatch Tray` 计划任务，按当前安装路径在登录时静默启动，使用普通权限，允许电池供电。关闭后保留任务，再开启会复用它。仅运行托盘不会自动注册任务。

这个开关只控制托盘。网关和 ngrok 是否随托盘启动由 `AutoStart` 决定，Remote 由 `DesktopCommanderAutoStart` 决定。切换登录启动不会改写这些配置，也不会启停当前服务。

显示“任务冲突”时，请在 Windows 任务计划程序检查是否有重复任务或同名任务指向其他安装目录。托盘不会覆盖这些任务。显示“点击重查”时，检查任务计划程序服务和当前用户权限，点击该项重新读取状态。

- 网关检查设定端口的 `/health`。隧道检查 ngrok 本地会话及指向此端口的 HTTPS 映射。两者由原有启动和停止脚本一起管理。托盘左键单击在系统双击判定时间结束后打开菜单，右键立即打开相同菜单。双击时只执行原有动作，隧道在线时打开 ngrok 本地面板，其他情况打开项目目录。
- Remote 独立启停。进程数包含 npx、启动器和工作进程。子进程的 `--desktop-commander-threadpool-launcher-pid` 与系统记录的父进程一致时，托盘只检查该子进程。最后一条设备状态必须是本次启动后、最近 12 分钟内的就绪或在线心跳，且该进程有活动的非回环 TCP 连接时，显示已连接。存在多个独立工作进程、仅有旧日志或信息不足时，显示连接待确认。这些都是本机信号，未主动调用外部服务。
- 开启菜单时异步刷新，运行中按 `PollMs` 轮询。启停时加快刷新，用户手动停止后暂停相应服务的自动拉起。菜单前三行只读，圆点及右侧文字显示实际状态。网关与隧道一起启停，Remote 独立启停。重启操作在“重启服务”子菜单。方向键上下移动，向右展开子菜单，Esc 返回或取消确认。
- 复制私密地址需要网关健康、ngrok 会话在线、映射匹配，且本地地址与映射同源。完整地址仅在用户点击复制时写入剪贴板。日志菜单生成最近 500 行内可辨认的脱敏事件摘要。原始日志可能含敏感信息，请勿直接分享。

## 可选扩展服务与工具（Companions）

如果本机还运行了其他需要统一查看状态和快速访问的本地服务（例如 `FileBrowser`、`HAPI`、定时同步任务或常用目录），可以在本机 `scripts\tray\config.json` 中按需添加可选字段 `Companions`。该配置默认关闭且不随版本更新覆盖，点击托盘设置里的“重新加载配置”即可即时生效。

完整示例见 `examples\tray-companions.example.json`。支持三类纯本机项：

- `Services`：仅探测 `127.0.0.1:<Port>`（`ProbeType` 为 `http` 或 `tcp`），在主菜单展示只读状态行；可选配置 `Url`（仅允许 `http://` / `https://`）、`RestartScript`（仅允许 `.ps1`）或 `RestartTasks`（计划任务名）与 `StopPortOnRestart`。
- `Tasks`：触发本机计划任务（`TaskName`）或 `.ps1` 脚本（`Script`）；可选配置 `LogDir` / `LogFilter` / `DonePattern` 在菜单右侧显示最近完成时间并一键打开最新日志。
- `Folders`：在扩展子菜单中添加常用本地目录快捷入口。

请仅将私密域名与本机路径保存在本地 `config.json` 中，不要提交到公开仓库。

## 笔记本上的家里电脑入口

可在安装目录的本地 `scripts/tray/config.json` 中增加 `HomeComputer` 对象，保留其他字段，然后在托盘设置中重新加载配置。省略该对象就会隐藏入口并停止轮询。此项与本机 Companions 可同时使用。

| 字段 | 用途 |
| --- | --- |
| `NodeId`、`DnsName`、`Address` | 对应 Tailscale 目标设备的 ID、去掉末尾点的完整 ts.net 名称和 IPv4 地址。三个值必须匹配同一台设备。 |
| `SshAlias`、`CodePath`、`ProjectPath` | 已配置免密登录的 OpenSSH 别名、本机 Code.exe 完整路径、远端 Windows 项目目录（盘符加反斜杠，目录名称使用字母、数字、下划线或连字符）。需已安装 Remote-SSH。 |
| `Projects`、`Videos`、`Output` | 三个已有的持久映射盘符，均带冒号。只打开已映射到此 Tailscale IPv4 的共享盘。 |

菜单打开或手动刷新时会触发后台探测，平时每 45 秒探测一次。在线表示收到指定设备的 Tailscale ping 响应。设备标记离线、未收到响应、本机未连接和无法核实身份分别显示。探测不触发服务恢复，也不修改代理、SSH 或共享设置。审片台和 HAPI 分别使用该设备 HTTPS 的 8443 和 443 端口。请将实际设备信息仅保存在本机。

展开「家里电脑」时单独检查各入口，15 秒内复用本轮结果。「刷新状态」可主动复查。两项网页均验证 HTTPS 响应及页面标识，不代表后台任务正常。SSH 采用非交互登录并核对已知主机，VS Code 的「环境就绪」还要求编辑器、默认扩展目录中的 Remote-SSH 和远端项目目录存在，不代表编辑器已经连接。共享盘逐个检查持久映射和根目录，不写入文件。探测失败时仍保留手动打开入口。

Windows 更新器只替换发布清单内的程序文件，不会写入本机配置。存在 `HomeComputer` 时，检查缓存、下载完成和安装前会核对包内托盘脚本头部的 `# GemLatch-Capability: HomeComputer/1` 声明。缺少声明的旧包不会被标记为可安装。保留此功能的后续版本应保留声明及回归测试。手工解压覆盖安装目录不经过该检查。

## Win11 通知和图标

托盘、预览程序和通知共用 `gemlatch.svg` 的 20B 极光飞矢。托盘保留 12 种双服务状态。通知栏顶部的发送方和正文使用全彩应用图标，状态变化通过文字表达。 `render-icons.ps1` 根据系统深浅主题、图源和渲染器版本管理 `.icons` 缓存。修改图源后重新启动托盘即可，缓存缺失或损坏时自动重建。

正式托盘以当前用户身份在 `HKCU\Software\Classes\AppUserModelId\GemLatch.Tray` 登记显示名称和本地 PNG，使用 Windows 原生通知。通知权限由 Windows 管理。注册或发送失败时记录简短日志，托盘继续监控。预览程序、截图模式和普通回归测试均不注册正式身份。已有的历史通知不会被修改。

在项目根目录运行 `powershell -NoProfile -File tests\notifications.ps1` 验证图标和通知内容。附加 `-WindowsIntegration` 会使用一次性测试身份静默投递通知，从 Windows 通知中心回读后清除测试记录与注册项。

## 工作区和授权

Windows 便携版请完整解压到独立、可写的普通文件夹。双击 `start.bat` 或 `start-delegate.bat` 后可以直接回车。首次没有配置时，主工作区是实际 `gemlatch.exe` 所在目录。快捷方式的“起始位置”、调用方的当前目录以及上一级目录都不会自动获得授权。临时解包、系统目录、用户主目录、盘符根等位置不适合作为默认工作区，遇到拒绝请移到专用文件夹或显式选择项目。托盘和启动脚本仍需可写的程序目录保存运行状态。

命令行指定的 `--root`、启动脚本的 `-Workspace` 或本次输入优先，随后读取 `GEMINI_MCP_WORKSPACE`、托盘 `config.json` 中的 `Workspace`、`.runtime/last-workspace.txt`。托盘启动服务时明确传入自己的工作区。保存的路径失效时请修正原配置。已有 `extra_read_roots`、`extra_write_roots` 继续按原策略生效。放在程序目录中的普通项目文件也在主授权范围内。网关对程序、启动脚本、授权文件、凭据、运行状态和更新缓存设置保护。单独开启的 shell、自定义命令和 Desktop Commander 有各自的权限边界。

## 自动恢复

“托盘设置”里的“守护网关与隧道”和“守护 Remote”只对本次托盘会话生效，不改写登录启动、工作区或授权设置。通过托盘主动启动的服务默认受守护，明确关闭守护后尊重本次选择。已从外部启动的 Remote 在未配置自动启动时，需要在在线状态下手动开启守护。托盘退出时守护结束，服务继续运行。

收到 Windows 挂起通知时暂停轮询。恢复、网络重新可用或计时中断后，丢弃旧探测结果，重新核对地址，45 秒内加快检查。活进程的重新连接由 ngrok 和 Remote 客户端完成。托盘只在确定进程退出后尝试补启。菜单即时刷新，唤醒宽限期过后持续异常 30 秒才提醒，恢复稳定 10 秒后提醒一次。手动操作的反馈即时显示。

`AutoStart` 管理网关和 ngrok，`DesktopCommanderAutoStart` 独立管理 Remote。连续两次检测到缺失才尝试恢复。保持健康的一端继续运行，连接中、断开或状态不明的活进程有时间自行重连。重试间隔依次为 15、30、60、120、240、900 秒，之后每 15 分钟一次。连续正常一分钟后清零。手动停止会暂停本次托盘会话的对应守护。自定义权限参数不匹配、端口被占用、进程身份不符时，需要检查原启动设置。自动恢复不会猜测授权，也不会杀掉占用端口的其他程序。Cloudflare Quick Tunnel 仍可通过原脚本手动启动。

## Windows 便携版更新

托盘启动约 25 秒后自动检查 `exfeitu/gemlatch` 的最新正式版，正常间隔 12 小时。临时网络失败依次等待 2、10、60 分钟，恢复网络后可提前检查。请求受限、服务占用、文件或校验失败时等待 1 小时。在托盘 `config.json` 加入布尔值 `"AutoCheckUpdates": false` 并重新加载即可关闭自动检查。手动入口在“托盘设置 → 检查更新”。版本接口、校验清单和安装包逐跳使用系统代理设置，不保存代理凭据或签名下载链接。

托盘一级菜单的“托盘设置”右侧显示下载进度、缓存状态或失败类型。展开后可查看程序版本、重新检查或确认安装。启动时离线读取上次成功校验的记录并复核缓存摘要。没有校验记录的旧缓存只提示待核验。缓存不能授权安装，安装仍需联网重新获取可信版本和清单。临时网络问题保留已缓存的版本提示，重复检查同一包不重复发送下载通知。

当 GitHub API 返回 429 或配额用尽的 403 时，更新器会通过同一系统代理访问 `exfeitu/gemlatch` 的正式发布页，核对版本跳转和附件的 SHA-256 摘要。普通 403 不切换来源。附件摘要缺失、出现歧义、清单不一致或包超出大小限制，均会停止更新。不会读取 GitHub 登录凭据。发布页也受限时请等待重试。

发现更高的三段数字版本后，更新器校验包和清单并缓存到 `.runtime/updates`。安装时重新联网核验，逐文件原子替换程序和脚本，保留本地策略、配置、密钥、运行记录和第三方程序。更新不升级 Desktop Commander 或 ngrok。源代码检出目录请按源码流程维护。

### Windows x64 热更新（从 0.8.6 开始）

- 首次从 0.8.5 等旧版本迁移仍须安排一次停止网关和隧道。安装后用托盘启动普通便携版网关，或调用 `scripts\start.ps1 -Hot`。已在运行的旧进程不会被接管。直接运行 exe、源码构建目录、委派及 Web Lead 模式仍走停机安装。
- 默认下载后由用户确认安装。可在“托盘设置 → 空闲时自动热更新”开启自动切换。开关保存在本机 `.runtime/auto-hot-update`，不会重写 `config.json`。仅当网关通过热更新入口在线、服务没有启停操作、已联网核验新版本时才会自动安装。关闭自动检查后仍可手动检查，若希望每次手动确认安装，请同时关闭此开关。
- 入口进程持有原端口，网关工作进程通过私有管道处理请求。候选进程预热后最多等 12 秒寻找空闲窗口。已有请求未结束时放弃本次切换。切换期间新请求会短暂排队，不重放工具调用。通过版本、权限、健康状态和带密钥的 MCP 初始化检查后才提交。失败时恢复旧文件，已交出工作区时重新启动原版本。回退后，同次托盘会话不会对该版本反复自动尝试，可手动重试。
- 更新成功后托盘自动重启并沿用当前守护开关。入口进程本身在下次完整重启时换版。热更新用于常规请求与响应，响应上限 80 MiB，不支持无限流式响应。客户端自身的超时、主进程退出和提交后才发生的故障不在保连接或版本回滚保证范围内。

文件替换失败时自动回滚。保留的旧程序在 `.runtime/updates/backup-*`。意外中断时下次托盘启动尝试恢复，也可以在服务已停止后执行 `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\update.ps1 -Action Repair`。包校验信任 GitHub 和该仓库的发布权限，没有额外的离线签名。

### 从没有更新器的旧版过渡

旧版不会主动获取更新器。只有在受信仓库已有包含更新器的更高正式版后，才能使用下面的首次迁移流程。先备份安装目录，下载并核验新 ZIP，单独解压。退出旧托盘，停止旧网关和隧道。在新解压目录运行以下命令，按提示输入旧目录和准确标签。完成后从原目录启动托盘。

```powershell
$old = Read-Host '原安装文件夹'
$tag = Read-Host '已核验的版本标签，带 v'
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\update.ps1 -Action Install -InstallRoot $old -ExpectedTag $tag
```
