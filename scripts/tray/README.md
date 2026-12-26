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

原有入口为 `gemlatch-tray.ps1`，与 `TrayMenu.cs`、`probe.ps1`、`render-icons.ps1` 放在一起。实际启动会按现有 `config.json` 执行自动守护。保留本机配置，尤其是 `RepoRoot`、`Workspace`、端口、`AutoStart` 和 `DesktopCommanderAutoStart`。首次运行未配置时，两个自动启动选项均为关闭。启动服务前请检查工作区和授权范围，已有配置的选项保持原值。主题单独保存在 `appearance.txt`，默认跟随系统。登录启动只切换已有计划任务。

- 网关检查设定端口的 `/health`。隧道检查 ngrok 本地会话及指向此端口的 HTTPS 映射。两者由原有启动和停止脚本一起管理。托盘左键单击在系统双击判定时间结束后打开菜单，右键立即打开相同菜单。双击时只执行原有动作，隧道在线时打开 ngrok 本地面板，其他情况打开项目目录。
- Remote 独立启停。仅识别 Remote 启动器和工作进程。本次进程的设备日志确认就绪且有活动非回环 TCP 连接时，显示已连接。旧日志、多个工作进程或信息不足时保守显示连接待确认。这些都是本机信号，未主动调用外部服务。
- 开启菜单时异步刷新，运行中按 `PollMs` 轮询。启停时加快刷新，用户手动停止后暂停相应服务的自动拉起。菜单前三行只读，圆点及右侧文字显示实际状态。网关与隧道一起启停，Remote 独立启停。重启操作在“重启服务”子菜单。方向键上下移动，向右展开子菜单，Esc 返回或取消确认。
- 复制私密地址需要网关健康、ngrok 会话在线、映射匹配，且本地地址与映射同源。完整地址仅在用户点击复制时写入剪贴板。日志菜单生成最近 500 行内可辨认的脱敏事件摘要。原始日志可能含敏感信息，请勿直接分享。
