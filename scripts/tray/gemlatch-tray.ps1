#requires -Version 5.1
# GemLatch 托盘：状态监视 + 启动/停止 GemLatch（网关 + ngrok 隧道）与 Desktop Commander Remote
# 状态来源：127.0.0.1:<Port>/health 与 ngrok 的 4040 API
# 启停走 scripts\start.ps1 / stop.ps1，在本进程内用 runspace 跑（不拉子进程，
# 因为部分环境的安全策略会拦截 Start-Process 拉起 powershell.exe）
#
# 用法：由计划任务在登录时隐藏启动，或直接
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tray\gemlatch-tray.ps1
# 首次运行会在本目录生成 config.json（本机路径，不入库）与 gemlatch-*.ico。

param([string]$CaptureDirectory)

$AppDir = $PSScriptRoot
if (-not $AppDir) { $AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path }

$ErrorLog   = Join-Path $AppDir 'last-error.txt'
$StatusLog  = Join-Path $AppDir 'tray-log.txt'
$ConfigPath = Join-Path $AppDir 'config.json'
$CheckFile  = Join-Path $AppDir 'icon-check.txt'

trap {
    $failure = 'Tray failure at line {0} ({1})' -f $_.InvocationInfo.ScriptLineNumber, $_.Exception.GetType().Name
    if ($CaptureDirectory) { [Console]::Error.WriteLine($failure) }
    else { Set-Content -LiteralPath $ErrorLog -Value $failure -Encoding UTF8 }
    exit 1
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ErrorActionPreference = 'Stop'
Add-Type -Path (Join-Path $AppDir 'TrayMenu.cs') -ReferencedAssemblies System.Drawing,System.Windows.Forms
[GemLatch.TrayMenu]::EnableDpi()
. (Join-Path $AppDir 'probe.ps1')
$ProgressPreference    = 'SilentlyContinue'

# Capture exits before task discovery, icon generation, timers and service actions.
if (-not $CaptureDirectory) {
    $mutex = [System.Threading.Mutex]::new($false, 'GemLatchTray_SingleInstance')
    try { if (-not $mutex.WaitOne(0)) { exit 0 } } catch [Threading.AbandonedMutexException] {}
    if ((Test-Path -LiteralPath $StatusLog) -and ((Get-Item -LiteralPath $StatusLog).Length -gt 262144)) {
        Move-Item -LiteralPath $StatusLog -Destination ($StatusLog + '.old') -Force
    }
}

function Write-Log {
    param([string]$Message)
    if ($CaptureDirectory) { return }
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
        AutoStart                 = $false
        DesktopCommanderAutoStart = $false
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
            Write-Log 'config parse failed'
            throw
        }
    } elseif (-not $CaptureDirectory) {
        $text = $cfg | ConvertTo-Json
        [System.IO.File]::WriteAllText($ConfigPath, $text, (New-Object System.Text.UTF8Encoding($false)))
        Write-Log 'config.json created with defaults'
    }
    foreach ($key in 'Port','NgrokApiPort') {
        if ([int]$cfg[$key] -lt 1 -or [int]$cfg[$key] -gt 65535) { throw 'Invalid port' }
    }
    $cfg.PollMs = [math]::Max(1000,[int]$cfg.PollMs)
    return $cfg
}

$script:Cfg            = Get-Config
$script:View = [GemLatch.Snapshot]::new()
$script:View.Port = $Cfg.Port
$script:View.ApiPort = $Cfg.NgrokApiPort
$script:Ui = [GemLatch.TrayMenu]::new($false)
$ThemeFile = Join-Path $AppDir 'appearance.txt'

function Set-ProbeView($Result) {
    foreach ($key in 'Gateway','Tunnel','Remote','Version','Tools','Processes','CanCopy','HasLog') {
        $script:View.$key = $Result.$key
    }
    $script:View.Stamp = Get-Date -Format 'HH:mm:ss'
    $script:View.Refreshing = $false
    $script:Origin = $Result.Origin
}

if ($CaptureDirectory) {
    Set-ProbeView (Get-TrayProbe $Cfg)
    $logoFile = Join-Path $AppDir "gemlatch-$($View.Pair)-$($View.RemoteIcon).ico"
    if (Test-Path -LiteralPath $logoFile) { $Ui.Logo = [Drawing.Icon]::new($logoFile,48,48) }
    $Ui.Update($View)
    $menu = $Ui.Root
    foreach ($mode in 'light','dark') {
        $Ui.Theme = $mode
        foreach ($dpi in 96,120,144,192) {
            $Ui.FixedDpi = $dpi
            $Ui.Prepare()
            $menu.Size = $menu.GetPreferredSize([Drawing.Size]::Empty)
            $bmp = $Ui.CaptureMenu($menu)
            $bmp.Save((Join-Path $CaptureDirectory "current-$mode-$dpi.png"),[Drawing.Imaging.ImageFormat]::Png)
            $bmp.Dispose()
        }
    }
    $View.Tip
    if ($Ui.Logo) { $Ui.Logo.Dispose() }
    $Ui.Dispose()
    return
}

if (Test-Path -LiteralPath $ThemeFile) {
    $mode = [IO.File]::ReadAllText($ThemeFile).Trim()
    if ($mode -in 'light','dark','system') { $Ui.Theme=$mode; $Ui.Prepare() }
}

$script:StartAttempts = $script:DcStartAttempts = 0
$script:LastAttempt = $script:DcLastAttempt = [datetime]::MinValue
$script:SuppressAuto = $script:DcSuppressAuto = $false
$script:NextPoll = [datetime]::MinValue
$script:Generation = 0
$script:Previous = ''
$script:Origin = ''
$script:StartJob = $script:StopJob = $null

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

function Close-ScriptJob($Job) {
    $Job.PS.Dispose()
    $Job.Runspace.Dispose()
}

# Never forward start.ps1 host messages, node output or raw exception text to the tray log.
function Complete-ScriptJob($Job) {
    try {
        [void]$Job.PS.EndInvoke($Job.Handle)
        return -not $Job.PS.HadErrors
    } catch { return $false }
    finally { Close-ScriptJob $Job }
}

function Start-GemLatch {
    $scriptPath = Join-Path $script:Cfg.RepoRoot 'scripts\start.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        Write-Log 'start aborted: missing file'
        return $false
    }

    $params = @{ RedactUrl = $true; Workspace = [string]$script:Cfg.Workspace; Port = [int]$script:Cfg.Port }
    if ($script:Cfg.NgrokDomain) { $params['NgrokDomain'] = [string]$script:Cfg.NgrokDomain }

    try {
        $script:StartJob = Start-ScriptJob -Path $scriptPath -Params $params
        Write-Log 'start launched'
        return $true
    } catch {
        Write-Log 'start error'
        return $false
    }
}

function Stop-GemLatch {
    $scriptPath = Join-Path $script:Cfg.RepoRoot 'scripts\stop.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        Write-Log 'stop aborted: missing file'
        return $false
    }
    try {
        $script:StopJob = Start-ScriptJob -Path $scriptPath -Params @{ Port = [int]$script:Cfg.Port }
        Write-Log 'stop launched'
        return $true
    } catch {
        Write-Log 'stop error'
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
        Write-Log 'dc start aborted: missing file'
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
        Write-Log 'dc start launched'
        return $true
    } catch {
        Write-Log 'dc start error'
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
            $process = Get-Process -Id $p.ProcessId -ErrorAction Stop
            if ($process.ProcessName -ne 'node' -or [Math]::Abs(($process.StartTime-$p.CreationDate).TotalMilliseconds) -gt 2) { continue }
            Stop-Process -InputObject $process -Force -ErrorAction Stop
            [void]$process.WaitForExit(500)
            $stopped++
        } catch { }
    }
    Write-Log ('dc stop: terminated {0}/{1} process(es)' -f $stopped, $procs.Count)
    return ($stopped -eq $procs.Count)
}

# ---- 图标 ----
# 双状态图标是生成物（不入库）：20B 右上与左下显示网关和隧道，左上与右下显示 Remote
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
        Write-Log 'icon render failed'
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


$Ui.Attach($notify)
try {
    $script:Task = Get-ScheduledTask -ErrorAction Stop | Where-Object {
        @($_.Actions | Where-Object { $_.Arguments -match '(?i)(?:^|[\\/])gemlatch-tray\.ps1(?=["\s]|$)' }).Count -gt 0
    } | Select-Object -First 1
    $View.HasTask = [bool]$Task
    $View.Login = $Task -and $Task.State -ne 'Disabled'
} catch { Write-Log 'login task unavailable' }

function Show-Notice([string]$Title, [string]$Message, [string]$Kind='Info') {
    $notify.ShowBalloonTip(3500,$Title,$Message,[System.Windows.Forms.ToolTipIcon]$Kind)
}

function Publish-View {
    $icon = $Icons["$($View.Pair)-$($View.RemoteIcon)"]
    $Ui.Logo = $icon
    $Ui.Update($View)
    if ($icon -and $notify.Icon -ne $icon) { $notify.Icon = $icon }
    $notify.Text = $View.Tip
}

function Request-Probe {
    $script:NextPoll = [datetime]::MinValue
}

function Invoke-ServiceChange([string]$Command) {
    $dc = $Command.StartsWith('dc')
    $verb = $Command -replace '^(dc|group)',''
    if (($dc -and $View.RemoteOperation) -or (-not $dc -and $View.Operation)) { return }
    $script:Generation++
    $ok = $false
    try {
        if ($dc) {
            $script:DcSuppressAuto = $verb -eq 'Stop'
            if ($verb -ne 'Start' -and -not (Stop-DesktopCommander)) { throw 'Remote stop failed' }
            if ($verb -ne 'Stop') {
                $script:DcStartAttempts++
                $script:DcLastAttempt = Get-Date
                if (-not (Start-DesktopCommander)) { throw 'Remote start failed' }
            }
            $View.RemoteOperation = $verb.ToLowerInvariant()
            $View.Remote = if ($verb -eq 'Stop') { 'stopping' } else { 'starting' }
            $ok = $true
        } else {
            $script:SuppressAuto = $verb -eq 'Stop'
            if ($verb -eq 'Start') {
                $script:StartAttempts++
                $script:LastAttempt = Get-Date
                $ok = Start-GemLatch
            } else { $ok = Stop-GemLatch }
            if ($ok) {
                $View.Operation = $verb.ToLowerInvariant()
                $View.CanCopy = $false
                $View.Gateway = $View.Tunnel = if ($verb -eq 'Stop') { 'stopping' } else { 'starting' }
            }
        }
    } catch { Write-Log "$Command failed" }
    if (-not $ok) { Show-Notice '操作失败' '请检查本机配置和托盘日志。' Warning }
    else { Show-Notice 'GemLatch' $View.Tip }
    Publish-View
    Request-Probe
}

# Complete service jobs before accepting a probe. A probe started before a change
# must never re-enable controls or trigger another automatic start.
function Update-Jobs {
    if ($script:StopJob -and $script:StopJob.Handle.IsCompleted) {
        $success = Complete-ScriptJob $script:StopJob
        $script:StopJob = $null
        $restart = $View.Operation -eq 'restart'
        $View.Operation = ''
        $script:Generation++
        if (-not $success) {
            $script:SuppressAuto = $true
            Write-Log 'stop failed'
            Show-Notice '停止失败' '请检查网关与隧道的状态。' Warning
        } elseif ($restart) { Invoke-ServiceChange 'groupStart' }
        Request-Probe
    }
    if ($script:StartJob -and $script:StartJob.Handle.IsCompleted) {
        $success = Complete-ScriptJob $script:StartJob
        $script:StartJob = $null
        $View.Operation = ''
        $script:Generation++
        $script:LastAttempt = Get-Date
        if (-not $success) {
            Write-Log 'start failed'
            Show-Notice '网关或隧道启动失败' '请检查配置、端口占用和隧道授权。' Warning
        }
        Request-Probe
    }
}

function Receive-Probe($Result) {
    Set-ProbeView $Result
    if ($View.Operation -eq 'stop') {
        if ($View.Gateway -ne 'off') { $View.Gateway='stopping' }
        if ($View.Tunnel -ne 'off') { $View.Tunnel='stopping' }
    } elseif ($View.Operation) {
        if ($View.Gateway -ne 'online') { $View.Gateway='starting' }
        if ($View.Tunnel -ne 'online') { $View.Tunnel='starting' }
    }
    if ($View.Operation) { $View.CanCopy = $false }
    if ($View.RemoteOperation -in 'start','restart' -and $View.Remote -eq 'off' -and
        ((Get-Date)-$DcLastAttempt).TotalSeconds -lt 3) { $View.Remote='starting' }
    else { $View.RemoteOperation='' }
    Publish-View

    $state = "$($View.Gateway) $($View.Tunnel) $($View.Remote)"
    if ($state -ne $script:Previous) {
        Write-Log "state $state"
        if ($script:Previous -and -not $View.Operation -and -not $View.RemoteOperation) {
            $severity = if ($state -match 'lost|error') { 'Warning' } else { 'Info' }
            Show-Notice 'GemLatch' $View.Tip $severity
        }
        $script:Previous = $state
    }
    if ($View.Gateway -eq 'online') { $script:StartAttempts=0 }
    if ($View.Remote -eq 'online') { $script:DcStartAttempts=0 }
    if ($script:Confirming) { return }
    if ($View.Gateway -in 'off','error' -and -not $View.Operation -and $Cfg.AutoStart -and
        -not $SuppressAuto -and $StartAttempts -lt 5 -and ((Get-Date)-$LastAttempt).TotalSeconds -ge 45) {
        Invoke-ServiceChange 'groupStart'
    }
    if ($View.Remote -eq 'off' -and -not $View.RemoteOperation -and $Cfg.DesktopCommanderAutoStart -and
        -not $DcSuppressAuto -and $DcStartAttempts -lt 5 -and ((Get-Date)-$DcLastAttempt).TotalSeconds -ge 45) {
        Invoke-ServiceChange 'dcStart'
    }
}

$probeWorker = [powershell]::Create()
$script:Pending = $null

function Update-Tray {
    Update-Jobs
    if ($script:Pending) {
        if (-not $script:Pending.IsCompleted) { return }
        $result = $null
        try { $result = $probeWorker.EndInvoke($script:Pending) | Select-Object -Last 1 }
        catch { Write-Log 'probe failed' }
        $script:Pending = $null
        if ($script:ProbeGeneration -eq $script:Generation) {
            if ($result -and $result.Gateway) { Receive-Probe $result }
            else {
                $View.Gateway=$View.Tunnel=$View.Remote='unknown'
                $View.CanCopy=$View.Refreshing=$false
                Publish-View
            }
        }
    }
    if ((Get-Date) -lt $script:NextPoll) { return }
    $fast = $View.Operation -or $View.RemoteOperation -or $View.Remote -in 'connecting','starting'
    $ms = if ($fast) { 1000 } else { $Cfg.PollMs }
    $script:NextPoll = (Get-Date).AddMilliseconds($ms)
    $script:ProbeGeneration = $script:Generation
    $probeWorker.Commands.Clear()
    $probeWorker.Streams.ClearStreams()
    [void]$probeWorker.AddScript('param($path,$config) . $path; Get-TrayProbe $config')
    [void]$probeWorker.AddArgument((Join-Path $AppDir 'probe.ps1')).AddArgument($Cfg)
    $script:Pending = $probeWorker.BeginInvoke()
}

function Open-Panel { Start-Process ('http://127.0.0.1:{0}' -f $Cfg.NgrokApiPort) }

# Old host output can include full endpoints, and Remote pairing codes can
# occupy a line of their own. Only pass recognized events to Notepad.
function Get-LogSummary([string]$Path,[bool]$Remote) {
    foreach ($line in Get-Content -LiteralPath $Path -Encoding UTF8 -Tail 500) {
        if ($Remote) {
            $event = Get-RemoteEvent ($line -replace '^[^a-zA-Z]+','')
            if ($event) { 'Remote  ·  ' + [GemLatch.Snapshot]::Label($event) }
        } elseif ($line -match '^\[\d\d-\d\d \d\d:\d\d:\d\d\] (?:state (?:[a-z]+ ){2}[a-z]+|tray started|config reloaded|(?:dc )?(?:start|stop) (?:launched|failed|error|aborted: missing file)|dc stop: terminated \d+/\d+ process\(es\)|command [a-z]+ failed|probe failed|tick failed at \d+|login task unavailable|config parse failed)$') {
            $line
        }
    }
}

function Open-LogSummary([bool]$Remote) {
    $files = if ($Remote) {
        foreach ($name in 'desktop-commander.stdout.log','desktop-commander.stderr.log') {
            Join-Path $Cfg.RepoRoot ".runtime\$name"
        }
    } else { $StatusLog }
    $summary = @('GemLatch  ·  最近的状态事件（已隐藏原始输出与凭据）','')
    foreach ($path in $files) {
        if (Test-Path -LiteralPath $path) {
            $summary += [IO.Path]::GetFileName($path)
            $summary += @(Get-LogSummary $path $Remote)
        }
    }
    $file = Join-Path $AppDir $(if ($Remote) { 'remote-view.log' } else { 'tray-view.log' })
    $summary | Set-Content -LiteralPath $file -Encoding UTF8
    Start-Process notepad.exe ('"'+$file+'"')
}

function Invoke-TrayCommand([string]$Command) {
    switch -Regex ($Command) {
        '^(group|dc)(Start|Stop|Restart)$' {
            if (-not $Command.EndsWith('Start')) {
                $script:Confirming = $true
                try { if (-not $Ui.Confirm($Command)) { return } }
                finally { $script:Confirming = $false }
            }
            if ($Command.StartsWith('dc')) { $script:DcStartAttempts=0 } else { $script:StartAttempts=0 }
            Invoke-ServiceChange $Command
        }
        '^private$' {
            if (-not $View.CanCopy) { return }
            $endpoint = Read-PrivateEndpoint $Cfg.RepoRoot $Origin
            if (-not $endpoint) { Request-Probe; Show-Notice '地址已变化' '请刷新后重试。' Warning; return }
            [Windows.Forms.Clipboard]::SetText($endpoint)
            Show-Notice '已复制私密 MCP 地址' '地址包含密钥，请勿公开分享。'
        }
        '^public$' {
            if ($Origin -and $View.Tunnel -eq 'online') {
                [Windows.Forms.Clipboard]::SetText($Origin)
                Show-Notice '已复制公网地址' '仅包含公网域名。'
            }
        }
        '^panel$' { Open-Panel }
        '^workspace$' { Start-Process explorer.exe ('"'+$Cfg.Workspace+'"') }
        '^repo$' { Start-Process explorer.exe ('"'+$Cfg.RepoRoot+'"') }
        '^log$' { Open-LogSummary $false }
        '^dcLog$' { Open-LogSummary $true }
        '^refresh$' { $View.Refreshing=$true; Publish-View; Request-Probe
            $Ui.Root.Show($script:MenuAnchor) }
        '^reload$' {
            if ($View.Operation -or $View.RemoteOperation) { Show-Notice '正在启停服务' '请稍后重新加载配置。'; return }
            $script:Cfg = Get-Config
            $script:Generation++
            $View.Port=$Cfg.Port
            $View.ApiPort=$Cfg.NgrokApiPort
            $View.Gateway=$View.Tunnel=$View.Remote='checking'
            $View.CanCopy=$false
            $script:Origin=''
            Publish-View
            Request-Probe
            Write-Log 'config reloaded'
            Show-Notice '已重新加载配置' '正在刷新服务状态。'
        }
        '^login$' {
            if (-not $Task) { return }
            if ($View.Login) { $Task | Disable-ScheduledTask -ErrorAction Stop | Out-Null }
            else { $Task | Enable-ScheduledTask -ErrorAction Stop | Out-Null }
            $View.Login = -not $View.Login
            Publish-View
        }
        '^(dark|light|system)$' {
            [IO.File]::WriteAllText($ThemeFile,$Command)
            $Ui.Theme=$Command
            $Ui.Prepare()
        }
        '^exit$' { $timer.Stop(); $context.ExitThread() }
    }
}

$Ui.add_Command({
    param($key)
    try { Invoke-TrayCommand $key }
    catch { Write-Log "command $key failed"; Show-Notice '操作失败' '请检查配置和当前用户权限。' Warning }
})
$Ui.Root.add_Opened({ $script:MenuAnchor=$Ui.Root.Location })
$Ui.add_Refresh({ Request-Probe })
$Ui.add_ActivatePanel({
    if ($View.Tunnel -eq 'online') { Open-Panel }
    else { Start-Process explorer.exe ('"'+$Cfg.RepoRoot+'"') }
})
$timer = [Windows.Forms.Timer]::new()
$timer.Interval = 180
$timer.add_Tick({
    try { Update-Tray }
    catch { Write-Log ('tick failed at {0}' -f $_.InvocationInfo.ScriptLineNumber) }
})
try {
    Write-Log 'tray started'
    Publish-View
    Update-Tray
    $timer.Start()
    [Windows.Forms.Application]::Run($context)
} finally {
    $timer.Dispose()
    $notify.Visible = $false
    $notify.Dispose()
    $Ui.Dispose()
    foreach ($icon in $Icons.Values) { $icon.Dispose() }
    $probeWorker.Dispose()
    $context.Dispose()
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}
