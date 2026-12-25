#requires -Version 5.1
# GemLatch 托盘：状态监视 + 启动/停止 GemLatch（网关 + ngrok 隧道）与 Desktop Commander Remote
# 状态来源：127.0.0.1:<Port>/health 与 ngrok 的 4040 API
# 启停走 scripts\start.ps1 / stop.ps1，在本进程内用 runspace 跑（不拉子进程，
# 因为部分环境的安全策略会拦截 Start-Process 拉起 powershell.exe）
#
# 用法：由计划任务在登录时隐藏启动，或直接
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tray\gemlatch-tray.ps1
# 首次运行会在本目录生成 config.json（本机路径，不入库）与 gemlatch-*.ico。

$AppDir = $PSScriptRoot
if (-not $AppDir) { $AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path }

$ErrorLog   = Join-Path $AppDir 'last-error.txt'
$StatusLog  = Join-Path $AppDir 'tray-log.txt'
$ConfigPath = Join-Path $AppDir 'config.json'
$CheckFile  = Join-Path $AppDir 'icon-check.txt'

trap {
    (($_ | Out-String) + "`r`n---- stack ----`r`n" + $_.ScriptStackTrace) |
        Set-Content -Path $ErrorLog -Encoding UTF8
    exit 1
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference    = 'SilentlyContinue'

# ---- 单实例 ----
$mutex = [System.Threading.Mutex]::new($false, 'GemLatchTray_SingleInstance')
if (-not $mutex.WaitOne(0)) { exit 0 }

try {
    if ((Test-Path -LiteralPath $StatusLog) -and ((Get-Item -LiteralPath $StatusLog).Length -gt 262144)) {
        Move-Item -LiteralPath $StatusLog -Destination ($StatusLog + '.old') -Force
    }
} catch { }

function Write-Log {
    param([string]$Message)
    try {
        $line = "[{0}] {1}" -f (Get-Date -Format 'MM-dd HH:mm:ss'), $Message
        Add-Content -LiteralPath $StatusLog -Value $line -Encoding UTF8
    } catch { }
}

# ---- 配置 ----
# 仓库根：从本脚本所在目录往上找带 Cargo.toml / gemlatch.exe 的那一层
function Find-RepoRoot {
    $d = $AppDir
    for ($i = 0; $i -lt 4; $i++) {
        $d = Split-Path -Parent $d
        if (-not $d) { break }
        if ((Test-Path -LiteralPath (Join-Path $d 'Cargo.toml')) -or (Test-Path -LiteralPath (Join-Path $d 'gemlatch.exe'))) { return $d }
    }
    return $null
}

function Get-Config {
    $repo = Find-RepoRoot
    if (-not $repo) { $repo = $AppDir }
    $ws = $env:GEMINI_MCP_WORKSPACE
    if ([string]::IsNullOrWhiteSpace($ws)) { $ws = Split-Path -Parent $repo }

    $cfg = [ordered]@{
        RepoRoot                  = $repo
        Workspace                 = $ws
        Port                      = 13006
        NgrokApiPort              = 4040
        NgrokDomain               = ''
        AutoStart                 = $true
        DesktopCommanderAutoStart = $true
        DesktopCommanderPackage   = '@wonderwhy-er/desktop-commander@latest'
        PollMs                    = 4000
    }

    if (Test-Path -LiteralPath $ConfigPath) {
        try {
            $j = (Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8) | ConvertFrom-Json
            foreach ($k in @($cfg.Keys)) {
                if ($null -ne $j.$k) { $cfg[$k] = $j.$k }
            }
        } catch {
            Write-Log ("config parse failed: {0}" -f $_.Exception.Message)
        }
    } else {
        $text = $cfg | ConvertTo-Json
        [System.IO.File]::WriteAllText($ConfigPath, $text, (New-Object System.Text.UTF8Encoding($false)))
        Write-Log 'config.json created with defaults'
    }
    return $cfg
}

$script:Cfg            = Get-Config
$script:State          = 'offline'
$script:Health         = $null
$script:Tunnel         = $null
$script:McpUrl         = $null
$script:StartJob       = $null
$script:StopJob        = $null
$script:PendingRestart = $false
$script:StartAttempts  = 0
$script:LastAttempt    = $null
$script:SuppressAuto   = $false
$script:GraceUntil     = $null

$script:DcState         = 'offline'
$script:DcStartAttempts = 0
$script:DcLastAttempt   = $null
$script:DcSuppressAuto  = $false
$script:DcGraceUntil    = $null
$script:DcStdoutLog     = Join-Path $script:Cfg.RepoRoot '.runtime\desktop-commander.stdout.log'
$script:DcStderrLog     = Join-Path $script:Cfg.RepoRoot '.runtime\desktop-commander.stderr.log'

# ---- 探测 ----
function Test-Health {
    try {
        $r = Invoke-RestMethod -Uri ('http://127.0.0.1:{0}/health' -f $script:Cfg.Port) -TimeoutSec 2 -Proxy $null -ErrorAction Stop
        if ($null -ne $r -and $r.status -eq 'ok') { return $r }
    } catch { }
    return $null
}

function Get-TunnelInfo {
    try {
        $r = Invoke-RestMethod -Uri ('http://127.0.0.1:{0}/api/tunnels' -f $script:Cfg.NgrokApiPort) -TimeoutSec 2 -ErrorAction Stop
        $list = @($r.tunnels)
        if ($list.Count -eq 0) { return $null }
        $hit = @($list | Where-Object { $_.proto -eq 'https' -and [string]$_.public_url -match '^https://' })
        if ($hit.Count -eq 0) { return $null }
        return $hit[0]
    } catch { }
    return $null
}

function Get-McpUrl {
    $f = Join-Path $script:Cfg.RepoRoot '.runtime\current-mcp-url.txt'
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    try {
        $v = ([System.IO.File]::ReadAllText($f)).Trim()
        if ([string]::IsNullOrWhiteSpace($v)) { return $null }
        return $v
    } catch { return $null }
}

function Get-GatewayProcesses {
    $list = @()
    try { $list = @(Get-CimInstance Win32_Process -Filter "Name = 'gemlatch.exe'" -ErrorAction Stop) } catch { }
    if ($list.Count -eq 0) { $list = @(Get-Process -Name 'gemlatch' -ErrorAction SilentlyContinue) }
    return $list
}

function Get-DesktopCommanderProcesses {
    try {
        return @(Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" -ErrorAction Stop |
            Where-Object { [string]$_.CommandLine -match '(?i)desktop-commander' })
    } catch {
        return @()
    }
}

function Get-DesktopCommanderState {
    param($Procs)
    $list = @($Procs)
    if ($list.Count -eq 0) { return 'offline' }
    foreach ($p in $list) {
        if ([string]$p.CommandLine -match '(?i)desktop-commander[\\/]dist[\\/]index\.js') {
            return 'running'
        }
    }
    return 'starting'
}

# ---- 脚本执行（进程内 runspace，不拉子进程）----
function Start-ScriptJob {
    param([string]$Path, [hashtable]$Params)

    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'
    $rs.ThreadOptions  = 'ReuseThread'
    $rs.Open()

    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddCommand($Path)
    foreach ($k in $Params.Keys) { [void]$ps.AddParameter($k, $Params[$k]) }

    $handle = $ps.BeginInvoke()
    return [pscustomobject]@{ PS = $ps; Handle = $handle; Runspace = $rs; Path = $Path }
}

function Complete-ScriptJob {
    param($Job, [string]$Tag)

    if (-not $Job -or -not $Job.Handle.IsCompleted) { return $false }

    try { [void]$Job.PS.EndInvoke($Job.Handle) } catch { Write-Log ("{0} threw: {1}" -f $Tag, $_.Exception.Message) }

    try {
        foreach ($rec in @($Job.PS.Streams.Information)) {
            $msg = [string]$rec.MessageData
            if (-not [string]::IsNullOrWhiteSpace($msg)) { Write-Log ("{0}| {1}" -f $Tag, $msg.Trim()) }
        }
        foreach ($e in @($Job.PS.Streams.Error)) {
            $msg = $e.ToString()
            if (-not [string]::IsNullOrWhiteSpace($msg)) { Write-Log ("{0}! {1}" -f $Tag, $msg.Trim()) }
        }
    } catch { }

    try { $Job.PS.Dispose() } catch { }
    try { $Job.Runspace.Dispose() } catch { }
    return $true
}

function Test-JobRunning {
    param($Job)
    return [bool]($Job -and -not $Job.Handle.IsCompleted)
}

# ---- 启停 ----
function Start-GemLatch {
    if (Test-JobRunning $script:StartJob) {
        Write-Log 'start skipped: previous start still running'
        return $false
    }
    $scriptPath = Join-Path $script:Cfg.RepoRoot 'scripts\start.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        Write-Log ('start aborted: {0} not found' -f $scriptPath)
        return $false
    }

    $params = @{ Workspace = [string]$script:Cfg.Workspace; Port = [int]$script:Cfg.Port }
    if ($script:Cfg.NgrokDomain) { $params['NgrokDomain'] = [string]$script:Cfg.NgrokDomain }

    try {
        $script:StartJob = Start-ScriptJob -Path $scriptPath -Params $params
        $script:StartAttempts++
        $script:LastAttempt = Get-Date
        Write-Log ('start launched (attempt {0}) workspace={1} port={2}' -f $script:StartAttempts, $script:Cfg.Workspace, $script:Cfg.Port)
        return $true
    } catch {
        Write-Log ('start error: {0}' -f $_.Exception.Message)
        return $false
    }
}

function Stop-GemLatch {
    if (Test-JobRunning $script:StartJob) {
        try { $script:StartJob.PS.Stop() } catch { }
        try { Complete-ScriptJob $script:StartJob 'start' | Out-Null } catch { }
        $script:StartJob = $null
    }
    $scriptPath = Join-Path $script:Cfg.RepoRoot 'scripts\stop.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        Write-Log ('stop aborted: {0} not found' -f $scriptPath)
        return $false
    }
    try {
        $script:StopJob = Start-ScriptJob -Path $scriptPath -Params @{ Port = [int]$script:Cfg.Port }
        Write-Log 'stop launched'
        return $true
    } catch {
        Write-Log ('stop error: {0}' -f $_.Exception.Message)
        return $false
    }
}

function Start-DesktopCommander {
    $existing = @(Get-DesktopCommanderProcesses)
    if ($existing.Count -gt 0) {
        Write-Log 'dc start skipped: already running'
        return $false
    }

    $nodeCmd = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $nodeCmd) {
        Write-Log 'dc start aborted: node.exe not found in PATH'
        return $false
    }
    $nodeExe = $nodeCmd.Source
    $npxCli  = Join-Path (Split-Path -Parent $nodeExe) 'node_modules\npm\bin\npx-cli.js'
    if (-not (Test-Path -LiteralPath $npxCli -PathType Leaf)) {
        Write-Log ('dc start aborted: {0} not found' -f $npxCli)
        return $false
    }

    $runtimeDir = Join-Path $script:Cfg.RepoRoot '.runtime'
    try { New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null } catch { }
    $script:DcStdoutLog = Join-Path $runtimeDir 'desktop-commander.stdout.log'
    $script:DcStderrLog = Join-Path $runtimeDir 'desktop-commander.stderr.log'

    $pkg = [string]$script:Cfg.DesktopCommanderPackage
    if ([string]::IsNullOrWhiteSpace($pkg)) { $pkg = '@wonderwhy-er/desktop-commander@latest' }
    $workDir = [string]$script:Cfg.Workspace
    if (-not (Test-Path -LiteralPath $workDir -PathType Container)) { $workDir = $script:Cfg.RepoRoot }

    try {
        $proc = Start-Process -FilePath $nodeExe `
            -ArgumentList @("""$npxCli""", '--yes', $pkg, 'remote') `
            -WorkingDirectory $workDir `
            -WindowStyle Hidden `
            -RedirectStandardOutput $script:DcStdoutLog `
            -RedirectStandardError $script:DcStderrLog `
            -PassThru
        $script:DcStartAttempts++
        $script:DcLastAttempt = Get-Date
        $script:DcGraceUntil  = (Get-Date).AddSeconds(25)
        Write-Log ('dc start launched (attempt {0}, pid={1}, pkg={2})' -f $script:DcStartAttempts, $proc.Id, $pkg)
        return $true
    } catch {
        Write-Log ('dc start error: {0}' -f $_.Exception.Message)
        return $false
    }
}

function Stop-DesktopCommander {
    $procs = @(Get-DesktopCommanderProcesses)
    if ($procs.Count -eq 0) {
        Write-Log 'dc stop: no running processes'
        return $true
    }
    $stopped = 0
    foreach ($p in $procs) {
        try {
            Stop-Process -Id ([int]$p.ProcessId) -Force -ErrorAction Stop
            $stopped++
        } catch { }
    }
    Write-Log ('dc stop: terminated {0}/{1} process(es)' -f $stopped, $procs.Count)
    return $true
}

# ---- 图标 ----
# 双状态图标是生成物（不入库）：左半 GemLatch（四芒星），右半 Desktop Commander（>）
$glIconKeys = @('online', 'local', 'alert', 'offline')
$dcIconKeys = @('on', 'starting', 'off')
$iconNames = @()
foreach ($gk in $glIconKeys) {
    foreach ($dk in $dcIconKeys) {
        $iconNames += ("gemlatch-{0}-{1}.ico" -f $gk, $dk)
    }
}
$missingIcons = @($iconNames | Where-Object { -not (Test-Path -LiteralPath (Join-Path $AppDir $_)) })
$renderer = Join-Path $AppDir 'render-icons.ps1'
if ($missingIcons.Count -gt 0 -and (Test-Path -LiteralPath $renderer)) {
    try {
        & $renderer -OutDir $AppDir | Out-Null
        Write-Log ('icons rendered on demand ({0} missing)' -f $missingIcons.Count)
    } catch {
        Write-Log ('icon render failed: {0}' -f $_.Exception.Message)
    }
}

function New-FallbackIcon {
    param([string]$Inner, [string]$Ring, [int]$Size = 16)

    $bmp = [System.Drawing.Bitmap]::new(64, 64)
    $g   = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)
    $bOuter = [System.Drawing.SolidBrush]::new([System.Drawing.ColorTranslator]::FromHtml($Ring))
    $bInner = [System.Drawing.SolidBrush]::new([System.Drawing.ColorTranslator]::FromHtml($Inner))
    $g.FillEllipse($bOuter, 1, 1, 62, 62)
    $g.FillEllipse($bInner, 15, 15, 34, 34)
    $g.Dispose()
    $h    = $bmp.GetHicon()
    $base = [System.Drawing.Icon]::FromHandle($h)
    return [System.Drawing.Icon]::new($base, $Size, $Size)
}

$script:IconSource = @{}
function Get-StateIcon {
    param([string]$FileName, [string]$Inner, [string]$Ring)

    $path = Join-Path $AppDir $FileName
    if (Test-Path -LiteralPath $path) {
        try {
            $sz  = [System.Windows.Forms.SystemInformation]::SmallIconSize
            $ico = [System.Drawing.Icon]::new($path, $sz.Width, $sz.Height)
            $script:IconSource[$FileName] = "ico:$($ico.Width)"
            return $ico
        } catch {
            $script:IconSource[$FileName] = 'ico-failed'
        }
    } else {
        $script:IconSource[$FileName] = 'missing'
    }
    return New-FallbackIcon -Inner $Inner -Ring $Ring
}

$fallbackColors = @{
    online  = @('#22C55E', '#14532D')
    local   = @('#F59E0B', '#78350F')
    alert   = @('#EF4444', '#7F1D1D')
    offline = @('#CBD5E1', '#334155')
}
$script:Icons = @{}
foreach ($gk in $glIconKeys) {
    foreach ($dk in $dcIconKeys) {
        $fn = "gemlatch-{0}-{1}.ico" -f $gk, $dk
        $fc = $fallbackColors[$gk]
        $script:Icons["$gk-$dk"] = Get-StateIcon -FileName $fn -Inner $fc[0] -Ring $fc[1]
    }
}

try {
    $lines = @(
        "time      = $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
        "smallIcon = $([System.Windows.Forms.SystemInformation]::SmallIconSize.Width)px"
    )
    foreach ($k in ($script:IconSource.Keys | Sort-Object)) { $lines += ("{0} = {1}" -f $k, $script:IconSource[$k]) }
    $lines | Set-Content -Path $CheckFile -Encoding UTF8
} catch { }

# ---- 托盘 ----
$context = [System.Windows.Forms.ApplicationContext]::new()

$notify = [System.Windows.Forms.NotifyIcon]::new()
$notify.Icon    = $script:Icons['offline-off']
$notify.Text    = 'GemLatch：检测中'
$notify.Visible = $true

$menu = [System.Windows.Forms.ContextMenuStrip]::new()
$menu.ShowImageMargin = $false

$miStatus    = [System.Windows.Forms.ToolStripMenuItem]::new('状态：检测中')
$miStatus.Enabled = $false
$miHealth    = [System.Windows.Forms.ToolStripMenuItem]::new('gemlatch：检测中')
$miHealth.Enabled = $false
$miDcHealth  = [System.Windows.Forms.ToolStripMenuItem]::new('Desktop Commander：检测中')
$miDcHealth.Enabled = $false
$miMcp       = [System.Windows.Forms.ToolStripMenuItem]::new('复制私密 MCP URL')
$miUrl       = [System.Windows.Forms.ToolStripMenuItem]::new('复制公网地址')
$miPanel     = [System.Windows.Forms.ToolStripMenuItem]::new('打开 ngrok 面板 (127.0.0.1:4040)')
$miSep1      = [System.Windows.Forms.ToolStripSeparator]::new()
$miStart     = [System.Windows.Forms.ToolStripMenuItem]::new('启动 GemLatch（网关 + 隧道）')
$miStop      = [System.Windows.Forms.ToolStripMenuItem]::new('停止 GemLatch')
$miRestart   = [System.Windows.Forms.ToolStripMenuItem]::new('重启 GemLatch')
$miSepDc     = [System.Windows.Forms.ToolStripSeparator]::new()
$miDcStart   = [System.Windows.Forms.ToolStripMenuItem]::new('启动 Desktop Commander')
$miDcStop    = [System.Windows.Forms.ToolStripMenuItem]::new('停止 Desktop Commander')
$miDcRestart = [System.Windows.Forms.ToolStripMenuItem]::new('重启 Desktop Commander')
$miDcLog     = [System.Windows.Forms.ToolStripMenuItem]::new('查看 Desktop Commander 日志')
$miSep2      = [System.Windows.Forms.ToolStripSeparator]::new()
$miWorkspace = [System.Windows.Forms.ToolStripMenuItem]::new('打开工作区文件夹')
$miRepo      = [System.Windows.Forms.ToolStripMenuItem]::new('打开 gemlatch 文件夹')
$miLog       = [System.Windows.Forms.ToolStripMenuItem]::new('查看托盘日志')
$miSep3      = [System.Windows.Forms.ToolStripSeparator]::new()
$miRefresh   = [System.Windows.Forms.ToolStripMenuItem]::new('立即刷新')
$miReload    = [System.Windows.Forms.ToolStripMenuItem]::new('重新加载配置')
$miAuto      = [System.Windows.Forms.ToolStripMenuItem]::new('开机自动启动（托盘）')
$miExit      = [System.Windows.Forms.ToolStripMenuItem]::new('退出（后台服务继续运行）')

# ---- 开机自启：找到指向本脚本的计划任务 ----
$script:TaskName = $null
foreach ($t in @(Get-ScheduledTask)) {
    $a = [string]$t.Actions.Arguments
    if ($a -match 'gemlatch-tray\.ps1') { $script:TaskName = $t.TaskName; break }
}

$miAuto.CheckOnClick = $true
$miAuto.Checked = $false
if ($script:TaskName) {
    try { if ((Get-ScheduledTask -TaskName $script:TaskName -ErrorAction Stop).State -ne 'Disabled') { $miAuto.Checked = $true } } catch { }
}

$miAuto.add_Click({
    if (-not $script:TaskName) { $miAuto.Checked = $false; return }
    try {
        if ($miAuto.Checked) { Enable-ScheduledTask  -TaskName $script:TaskName | Out-Null }
        else                 { Disable-ScheduledTask -TaskName $script:TaskName | Out-Null }
    } catch {
        $miAuto.Checked = -not $miAuto.Checked
    }
})

$miMcp.add_Click({
    if ($script:McpUrl) {
        try {
            [System.Windows.Forms.Clipboard]::SetText($script:McpUrl)
            $notify.ShowBalloonTip(3000, '已复制 MCP URL', '整条 URL 视为密码，不要发到公开场合。', [System.Windows.Forms.ToolTipIcon]::Info)
        } catch { }
    }
})
$miUrl.add_Click({
    if ($script:Tunnel) { try { [System.Windows.Forms.Clipboard]::SetText([string]$script:Tunnel.public_url) } catch { } }
})
$miPanel.add_Click({ Start-Process ('http://127.0.0.1:{0}' -f $script:Cfg.NgrokApiPort) })
$miWorkspace.add_Click({ Start-Process explorer.exe $script:Cfg.Workspace })
$miRepo.add_Click({ Start-Process explorer.exe $script:Cfg.RepoRoot })
$miLog.add_Click({ Start-Process notepad.exe $StatusLog })
$miRefresh.add_Click({ Update-Ui })
$miReload.add_Click({
    $script:Cfg = Get-Config
    Write-Log 'config reloaded'
    Update-Ui
})
$miStart.add_Click({
    $script:SuppressAuto = $false
    $script:StartAttempts = 0
    if (Start-GemLatch) {
        $notify.ShowBalloonTip(3000, 'GemLatch', '正在启动网关与隧道，通常 10-30 秒…', [System.Windows.Forms.ToolTipIcon]::Info)
    } else {
        $notify.ShowBalloonTip(4000, '启动失败', ('检查 {0}\scripts\start.ps1 与 config.json' -f $script:Cfg.RepoRoot), [System.Windows.Forms.ToolTipIcon]::Error)
    }
    Update-Ui
})
$miStop.add_Click({
    if ([System.Windows.Forms.MessageBox]::Show('停止 GemLatch？网关和公网隧道都会断开，Gemini 将无法连接。', 'GemLatch', 'YesNo', 'Warning') -eq 'Yes') {
        $script:SuppressAuto = $true
        Stop-GemLatch | Out-Null
        Update-Ui
    }
})
$miRestart.add_Click({
    if ([System.Windows.Forms.MessageBox]::Show('重启 GemLatch？公网地址会短暂中断，MCP URL 可能变化。', 'GemLatch', 'YesNo', 'Question') -eq 'Yes') {
        $script:SuppressAuto = $false
        $script:StartAttempts = 0
        $script:PendingRestart = $true
        Stop-GemLatch | Out-Null
        Update-Ui
    }
})
$miDcStart.add_Click({
    $script:DcSuppressAuto = $false
    $script:DcStartAttempts = 0
    if (Start-DesktopCommander) {
        $notify.ShowBalloonTip(3000, 'Desktop Commander', '正在后台启动 Remote Desktop Commander…', [System.Windows.Forms.ToolTipIcon]::Info)
    } else {
        $notify.ShowBalloonTip(4000, 'Desktop Commander 启动失败', '检查 node.exe 与托盘日志。', [System.Windows.Forms.ToolTipIcon]::Error)
    }
    Update-Ui
})
$miDcStop.add_Click({
    if ([System.Windows.Forms.MessageBox]::Show('停止 Desktop Commander Remote？', 'Desktop Commander', 'YesNo', 'Warning') -eq 'Yes') {
        $script:DcSuppressAuto = $true
        Stop-DesktopCommander | Out-Null
        Update-Ui
    }
})
$miDcRestart.add_Click({
    $script:DcSuppressAuto = $false
    $script:DcStartAttempts = 0
    Stop-DesktopCommander | Out-Null
    Start-Sleep -Milliseconds 400
    Start-DesktopCommander | Out-Null
    Update-Ui
})
$miDcLog.add_Click({
    if (Test-Path -LiteralPath $script:DcStdoutLog) { Start-Process notepad.exe $script:DcStdoutLog }
    elseif (Test-Path -LiteralPath $script:DcStderrLog) { Start-Process notepad.exe $script:DcStderrLog }
    else { Start-Process notepad.exe $StatusLog }
})
$miExit.add_Click({
    $notify.Visible = $false
    $notify.Dispose()
    $context.ExitThread()
})

$notify.add_DoubleClick({
    if ($script:Tunnel) { Start-Process ('http://127.0.0.1:{0}' -f $script:Cfg.NgrokApiPort) }
    else { Start-Process explorer.exe $script:Cfg.RepoRoot }
})

$menu.Items.AddRange([System.Windows.Forms.ToolStripItem[]]@(
    $miStatus, $miHealth, $miDcHealth, $miMcp, $miUrl, $miPanel, $miSep1,
    $miStart, $miStop, $miRestart, $miSepDc,
    $miDcStart, $miDcStop, $miDcRestart, $miDcLog, $miSep2,
    $miWorkspace, $miRepo, $miLog, $miSep3,
    $miRefresh, $miReload, $miAuto, $miExit
))
$notify.ContextMenuStrip = $menu

# ---- 状态刷新 ----
function Update-Ui {
    if (Complete-ScriptJob $script:StartJob 'start') {
        $script:StartJob = $null
        $script:LastAttempt = Get-Date
        # 启动刚结束的这段时间里状态会抖动（网关先起、隧道后通），不弹警告
        $script:GraceUntil = (Get-Date).AddSeconds(25)
    }
    if (Complete-ScriptJob $script:StopJob 'stop') {
        $script:StopJob = $null
        if ($script:PendingRestart) {
            $script:PendingRestart = $false
            Start-Sleep -Milliseconds 400
            Start-GemLatch | Out-Null
        }
    }

    $starting = Test-JobRunning $script:StartJob
    $stopping = Test-JobRunning $script:StopJob

    $script:Health = Test-Health
    $script:Tunnel = Get-TunnelInfo
    $script:McpUrl = Get-McpUrl
    $gw            = @(Get-GatewayProcesses)
    $dcProcs       = @(Get-DesktopCommanderProcesses)
    $dcPrev        = $script:DcState
    $script:DcState = Get-DesktopCommanderState -Procs $dcProcs
    $prev          = $script:State
    $port          = $script:Cfg.Port

    if ($script:Health) {
        if ($script:Tunnel) { $script:State = 'online' } else { $script:State = 'local' }
    } elseif ($script:Tunnel) {
        $script:State = 'alert'
    } else {
        $script:State = 'offline'
    }
    if ($starting -and $script:State -eq 'offline') { $script:State = 'starting' }

    $hostPart = ''
    if ($script:Tunnel) { $hostPart = ([string]$script:Tunnel.public_url) -replace '^https?://', '' }
    $dcTag = switch ($script:DcState) {
        'running'  { 'DC 运行中' }
        'starting' { 'DC 启动中' }
        default    { 'DC 未运行' }
    }

    $glIconKey = if ($script:State -eq 'starting') { 'local' } else { $script:State }
    $dcIconKey = switch ($script:DcState) {
        'running'  { 'on' }
        'starting' { 'starting' }
        default    { 'off' }
    }
    $pairIcon = $script:Icons["$glIconKey-$dcIconKey"]
    if (-not $pairIcon) { $pairIcon = $script:Icons['offline-off'] }
    $notify.Icon = $pairIcon

    switch ($script:State) {
        'online' {
            $tip = "GemLatch 在线 · $dcTag"
            if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }
            $notify.Text   = $tip
            $miStatus.Text = '状态：正常（网关 + 隧道）'
        }
        'local' {
            $tip = "GemLatch 仅本地 · $dcTag"
            if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }
            $notify.Text   = $tip
            $miStatus.Text = '状态：仅本地（Gemini 连不上）'
        }
        'alert' {
            $tip = "GemLatch 网关异常 · $dcTag"
            if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }
            $notify.Text   = $tip
            $miStatus.Text = '状态：隧道在，网关没响应'
        }
        'starting' {
            $tip = "GemLatch 启动中 · $dcTag"
            if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }
            $notify.Text   = $tip
            $miStatus.Text = '状态：启动中…'
        }
        default {
            $tip = "GemLatch 未运行 · $dcTag"
            if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }
            $notify.Text   = $tip
            $miStatus.Text = '状态：未运行'
        }
    }

    switch ($script:DcState) {
        'running' {
            $miDcHealth.Text    = "Desktop Commander：运行中（$($dcProcs.Count) 进程）"
            $miDcHealth.Enabled = $true
        }
        'starting' {
            $miDcHealth.Text    = 'Desktop Commander：启动中…'
            $miDcHealth.Enabled = $false
        }
        default {
            $miDcHealth.Text    = 'Desktop Commander：未运行'
            $miDcHealth.Enabled = $false
        }
    }
    $miDcStart.Enabled   = ($script:DcState -eq 'offline')
    $miDcStop.Enabled    = ($script:DcState -ne 'offline')
    $miDcRestart.Enabled = $true
    $miDcLog.Enabled     = (Test-Path -LiteralPath $script:DcStdoutLog) -or (Test-Path -LiteralPath $script:DcStderrLog)

    if ($script:Health) {
        $miHealth.Text    = "gemlatch 127.0.0.1:$port：ok（$($script:Health.tools) 工具 / v$($script:Health.version)）"
        $miHealth.Enabled = $true
    } elseif ($gw.Count -gt 0) {
        $miHealth.Text    = "gemlatch 127.0.0.1:$port：进程在，健康检查无响应"
        $miHealth.Enabled = $false
    } else {
        $miHealth.Text    = "gemlatch 127.0.0.1:$port：未运行"
        $miHealth.Enabled = $false
    }

    $miMcp.Enabled = [bool]($script:McpUrl -and $script:Health)
    if (-not $script:McpUrl) { $miMcp.Text = '复制私密 MCP URL（尚未生成）' }
    elseif (-not $script:Health) { $miMcp.Text = '复制私密 MCP URL（网关未就绪）' }
    else { $miMcp.Text = '复制私密 MCP URL' }

    $miUrl.Enabled = [bool]$script:Tunnel
    $miUrl.Text    = if ($script:Tunnel) { '复制公网地址：' + $hostPart } else { '复制公网地址（当前无地址）' }

    $busy = $starting -or $stopping
    $quiet = $busy
    if ($script:GraceUntil -and (Get-Date) -lt $script:GraceUntil) { $quiet = $true }
    $miStart.Enabled   = -not $busy -and ($script:State -ne 'online')
    $miStop.Enabled    = -not $busy
    $miRestart.Enabled = -not $busy

    if ($prev -ne $script:State) {
        Write-Log ('state {0} -> {1} (health={2}, tunnel={3}, gw={4})' -f $prev, $script:State, [bool]$script:Health, [bool]$script:Tunnel, $gw.Count)
        switch ($script:State) {
            'online'  { $notify.ShowBalloonTip(3000, 'GemLatch 已上线', ('公网 MCP 就绪：{0}' -f $hostPart), [System.Windows.Forms.ToolTipIcon]::Info) }
            'local'   { if (-not $quiet) { $notify.ShowBalloonTip(4000, '网关就绪但隧道未通', 'Gemini 现在连不上，检查 ngrok 是否正常。', [System.Windows.Forms.ToolTipIcon]::Warning) } }
            'alert'   { if (-not $quiet) { $notify.ShowBalloonTip(4000, '网关没有响应', ('隧道在，但 127.0.0.1:{0} 没服务，公网访问会 502。' -f $port), [System.Windows.Forms.ToolTipIcon]::Warning) } }
            'offline' { if (-not $quiet -and $prev -ne 'starting') { $notify.ShowBalloonTip(3000, 'GemLatch 已停止', '网关与隧道都不在了。', [System.Windows.Forms.ToolTipIcon]::Warning) } }
        }
    }

    if ($script:Health) { $script:StartAttempts = 0 }

    # 守护：健康检查不通时自动重试（最多 5 次，间隔 45 秒）；用户手动停止后不再干预
    if (-not $script:Health -and -not $busy -and $script:Cfg.AutoStart -and -not $script:SuppressAuto -and $script:StartAttempts -lt 5) {
        $canStart = $true
        if ($script:LastAttempt) { $canStart = ((Get-Date) - $script:LastAttempt).TotalSeconds -ge 45 }
        if ($canStart) { Start-GemLatch | Out-Null }
    }

    $dcQuiet = $false
    if ($script:DcGraceUntil -and (Get-Date) -lt $script:DcGraceUntil) { $dcQuiet = $true }
    if ($dcPrev -ne $script:DcState) {
        Write-Log ('dc state {0} -> {1} (procs={2})' -f $dcPrev, $script:DcState, $dcProcs.Count)
        switch ($script:DcState) {
            'running' { $notify.ShowBalloonTip(3000, 'Desktop Commander 已运行', 'Remote Desktop Commander 已就绪。', [System.Windows.Forms.ToolTipIcon]::Info) }
            'offline' { if (-not $dcQuiet -and $dcPrev -eq 'running') { $notify.ShowBalloonTip(3000, 'Desktop Commander 已停止', 'Remote Desktop Commander 进程已退出。', [System.Windows.Forms.ToolTipIcon]::Warning) } }
        }
    }
    if ($script:DcState -eq 'running') { $script:DcStartAttempts = 0 }
    if ($script:DcState -eq 'offline' -and $script:Cfg.DesktopCommanderAutoStart -and -not $script:DcSuppressAuto -and $script:DcStartAttempts -lt 5) {
        $canStartDc = $true
        if ($script:DcLastAttempt) { $canStartDc = ((Get-Date) - $script:DcLastAttempt).TotalSeconds -ge 45 }
        if ($canStartDc) { Start-DesktopCommander | Out-Null }
    }
}

# ---- 启动 ----
Write-Log ('tray start, repo={0} workspace={1} port={2} autostart={3} dcAutostart={4}' -f $script:Cfg.RepoRoot, $script:Cfg.Workspace, $script:Cfg.Port, $script:Cfg.AutoStart, $script:Cfg.DesktopCommanderAutoStart)

$timer = [System.Windows.Forms.Timer]::new()
$timer.Interval = [int]$script:Cfg.PollMs
if ($timer.Interval -lt 1000) { $timer.Interval = 1000 }
$timer.add_Tick({ Update-Ui })

Update-Ui
Remove-Item -LiteralPath $ErrorLog -Force -ErrorAction SilentlyContinue
$timer.Start()
[System.Windows.Forms.Application]::Run($context)
