#requires -Version 5.1
# GemLatch-Capability: HomeComputer/1
# GemLatch 托盘：状态监视 + 启动/停止 GemLatch（网关 + ngrok 隧道）与 Desktop Commander Remote
# 状态来源：127.0.0.1:<Port>/health 与 ngrok 的 4040 API
# 启停走 scripts\start.ps1 / stop.ps1，在本进程内用 runspace 跑（不拉子进程，
# 因为部分环境的安全策略会拦截 Start-Process 拉起 powershell.exe）
#
# 用法：由计划任务在登录时隐藏启动，或直接
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\tray\gemlatch-tray.ps1
# 首次运行会在本目录生成 config.json（本机路径，不入库）与 .icons 图标缓存。

param([string]$CaptureDirectory,[switch]$AfterUpdate,
      [ValidatePattern('^[01]{2}$')][string]$ResumeGuards)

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

# Resume an interrupted swap before loading any menu or service code.
if (!$CaptureDirectory -and (Test-Path -LiteralPath (Join-Path $AppDir '..\..\.runtime\updates\pending'))) {
    $ErrorActionPreference='Stop'
    & (Join-Path $AppDir '..\update.ps1') -Action Repair
    $AfterUpdate=$true
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ErrorActionPreference = 'Stop'
Add-Type -Path (Join-Path $AppDir 'TrayMenu.cs') -ReferencedAssemblies System.Drawing,System.Windows.Forms
[GemLatch.TrayMenu]::EnableDpi()
. (Join-Path $AppDir 'probe.ps1')
. (Join-Path $AppDir 'notifications.ps1')
. (Join-Path $AppDir '..\portable.ps1')
$ProgressPreference    = 'SilentlyContinue'

# Capture has a private icon cache and never registers a sender or controls services.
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

function Test-CompanionId([string]$Id) {
    return -not [string]::IsNullOrWhiteSpace($Id) -and ($Id -match '^[a-zA-Z0-9_-]{1,48}$')
}

function Resolve-CompanionConfig($Raw) {
    if (-not $Raw -or $Raw -isnot [pscustomobject]) { return $null }
    $title = if ($Raw.PSObject.Properties['MenuTitle'] -and $Raw.MenuTitle -is [string] -and -not [string]::IsNullOrWhiteSpace($Raw.MenuTitle)) {
        $Raw.MenuTitle.Trim()
    } else { '扩展服务与工具' }

    $services = New-Object System.Collections.ArrayList
    $seenSvc = @{}
    if ($Raw.PSObject.Properties['Services'] -and $null -ne $Raw.Services) {
        foreach ($item in @($Raw.Services)) {
            if (-not $item -or $item -isnot [pscustomobject]) { continue }
            $id = if ($item.PSObject.Properties['Id']) { [string]$item.Id } else { '' }
            $name = if ($item.PSObject.Properties['Name']) { [string]$item.Name } else { '' }
            if (-not (Test-CompanionId $id) -or [string]::IsNullOrWhiteSpace($name) -or $seenSvc.ContainsKey($id)) { continue }
            $port = 0
            try { $port = [int]$item.Port } catch { continue }
            if ($port -lt 1 -or $port -gt 65535) { continue }
            $probeType = if ($item.PSObject.Properties['ProbeType'] -and $item.ProbeType) { ([string]$item.ProbeType).ToLowerInvariant() } else { 'http' }
            if ($probeType -notin 'http','tcp') { $probeType = 'http' }
            $url = if ($item.PSObject.Properties['Url'] -and $item.Url -is [string] -and $item.Url -match '^https?://[^\s]+$') { $item.Url.Trim() } else { '' }
            $restartScript = if ($item.PSObject.Properties['RestartScript'] -and $item.RestartScript -is [string] -and $item.RestartScript -match '\.ps1$') { $item.RestartScript.Trim() } else { '' }
            $restartTasks = @()
            if ($item.PSObject.Properties['RestartTasks'] -and $null -ne $item.RestartTasks) {
                $restartTasks = @($item.RestartTasks | Where-Object { $_ -is [string] -and -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.Trim() })
            }
            $seenSvc[$id] = $true
            [void]$services.Add([pscustomobject]@{
                Id                = $id
                Name              = $name.Trim()
                ProbeType         = $probeType
                Port              = $port
                HealthPath        = if ($item.PSObject.Properties['HealthPath'] -and $item.HealthPath) { ([string]$item.HealthPath).TrimStart('/') } else { 'health' }
                HealthJsonField   = if ($item.PSObject.Properties['HealthJsonField'] -and $item.HealthJsonField) { [string]$item.HealthJsonField } else { '' }
                HealthJsonValue   = if ($item.PSObject.Properties['HealthJsonValue'] -and $null -ne $item.HealthJsonValue) { [string]$item.HealthJsonValue } else { '' }
                Url               = $url
                OpenLabel         = if ($item.PSObject.Properties['OpenLabel'] -and $item.OpenLabel) { ([string]$item.OpenLabel).Trim() } else { "打开 $($name.Trim())" }
                RestartLabel      = if ($item.PSObject.Properties['RestartLabel'] -and $item.RestartLabel) { ([string]$item.RestartLabel).Trim() } else { "重启 $($name.Trim())" }
                RestartScript     = $restartScript
                RestartTasks      = $restartTasks
                StopPortOnRestart = [bool]($item.PSObject.Properties['StopPortOnRestart'] -and $item.StopPortOnRestart)
                Tooltip           = if ($item.PSObject.Properties['Tooltip'] -and $item.Tooltip) { ([string]$item.Tooltip).Trim() } else { "127.0.0.1:$port" }
            })
        }
    }

    $tasks = New-Object System.Collections.ArrayList
    $seenTask = @{}
    if ($Raw.PSObject.Properties['Tasks'] -and $null -ne $Raw.Tasks) {
        foreach ($item in @($Raw.Tasks)) {
            if (-not $item -or $item -isnot [pscustomobject]) { continue }
            $id = if ($item.PSObject.Properties['Id']) { [string]$item.Id } else { '' }
            $label = if ($item.PSObject.Properties['Label']) { [string]$item.Label } else { '' }
            if (-not (Test-CompanionId $id) -or [string]::IsNullOrWhiteSpace($label) -or $seenTask.ContainsKey($id)) { continue }
            $taskName = if ($item.PSObject.Properties['TaskName'] -and $item.TaskName -is [string]) { $item.TaskName.Trim() } else { '' }
            $scriptPath = if ($item.PSObject.Properties['Script'] -and $item.Script -is [string] -and $item.Script -match '\.ps1$') { $item.Script.Trim() } else { '' }
            if (-not $taskName -and -not $scriptPath) { continue }
            $logDir = if ($item.PSObject.Properties['LogDir'] -and $item.LogDir -is [string]) { $item.LogDir.Trim() } else { '' }
            $seenTask[$id] = $true
            [void]$tasks.Add([pscustomobject]@{
                Id          = $id
                Label       = $label.Trim()
                TaskName    = $taskName
                Script      = $scriptPath
                LogDir      = $logDir
                LogFilter   = if ($item.PSObject.Properties['LogFilter'] -and $item.LogFilter) { ([string]$item.LogFilter).Trim() } else { '*.log' }
                LogLabel    = if ($item.PSObject.Properties['LogLabel'] -and $item.LogLabel) { ([string]$item.LogLabel).Trim() } else { "查看 $($label.Trim()) 日志" }
                DonePattern = if ($item.PSObject.Properties['DonePattern'] -and $item.DonePattern) { [string]$item.DonePattern } else { '' }
                RunningHint = if ($item.PSObject.Properties['RunningHint'] -and $item.RunningHint) { ([string]$item.RunningHint).Trim() } else { '运行中' }
            })
        }
    }

    $folders = New-Object System.Collections.ArrayList
    $seenFolder = @{}
    if ($Raw.PSObject.Properties['Folders'] -and $null -ne $Raw.Folders) {
        foreach ($item in @($Raw.Folders)) {
            if (-not $item -or $item -isnot [pscustomobject]) { continue }
            $id = if ($item.PSObject.Properties['Id']) { [string]$item.Id } else { '' }
            $label = if ($item.PSObject.Properties['Label']) { [string]$item.Label } else { '' }
            $path = if ($item.PSObject.Properties['Path'] -and $item.Path -is [string]) { $item.Path.Trim() } else { '' }
            if (-not (Test-CompanionId $id) -or [string]::IsNullOrWhiteSpace($label) -or [string]::IsNullOrWhiteSpace($path) -or $seenFolder.ContainsKey($id)) { continue }
            $seenFolder[$id] = $true
            [void]$folders.Add([pscustomobject]@{
                Id    = $id
                Label = $label.Trim()
                Path  = $path
            })
        }
    }

    if ($services.Count -eq 0 -and $tasks.Count -eq 0 -and $folders.Count -eq 0) { return $null }
    return [pscustomobject]@{
        MenuTitle = $title
        Services  = @($services)
        Tasks     = @($tasks)
        Folders   = @($folders)
    }
}

function New-CompanionUiConfig($Companions) {
    if (-not $Companions) { return $null }
    $spec = [GemLatch.CompanionConfig]::new()
    $spec.MenuTitle = [string]$Companions.MenuTitle
    foreach ($svc in @($Companions.Services)) {
        $s = [GemLatch.CompanionServiceSpec]::new()
        $s.Id = [string]$svc.Id
        $s.Name = [string]$svc.Name
        $s.Tooltip = [string]$svc.Tooltip
        $s.OpenLabel = [string]$svc.OpenLabel
        $s.RestartLabel = [string]$svc.RestartLabel
        $s.CanOpen = [bool]$svc.Url
        $s.CanRestart = [bool]($svc.RestartScript -or @($svc.RestartTasks).Count -gt 0)
        $spec.Services.Add($s)
    }
    foreach ($task in @($Companions.Tasks)) {
        $t = [GemLatch.CompanionTaskSpec]::new()
        $t.Id = [string]$task.Id
        $t.Label = [string]$task.Label
        $t.LogLabel = [string]$task.LogLabel
        $t.HasLog = [bool]$task.LogDir
        $spec.Tasks.Add($t)
    }
    foreach ($folder in @($Companions.Folders)) {
        $f = [GemLatch.CompanionFolderSpec]::new()
        $f.Id = [string]$folder.Id
        $f.Label = [string]$folder.Label
        $spec.Folders.Add($f)
    }
    return $spec
}

function Resolve-HomeComputer($Raw) {
    # An invalid optional shortcut must never prevent local services from loading.
    if (!$Raw) { return }
    foreach ($key in 'NodeId','Address','DnsName','SshAlias','CodePath','ProjectPath','Projects','Videos','Output') {
        if ($Raw.$key -isnot [string]) { return }
    }
    $addr=$null
    if (![Net.IPAddress]::TryParse($Raw.Address,[ref]$addr) -or $addr.ToString() -cne $Raw.Address -or
        $Raw.Address -notmatch '^100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.' -or
        $Raw.NodeId -notmatch '\A[a-z0-9_-]+\z' -or
        $Raw.DnsName -notmatch '\A[a-z0-9-]+(?:\.[a-z0-9-]+)+\.ts\.net\z' -or
        $Raw.SshAlias -notmatch '\A[a-z0-9][a-z0-9_.-]*\z' -or
        $Raw.CodePath -notmatch '\A[a-z]:\\[^":*?<>|\r\n]+\\Code\.exe\z' -or
        $Raw.ProjectPath -notmatch '\A[a-z]:\\[\w-]+(?:\\[\w-]+)*\z') { return }
    $letters=@($Raw.Projects,$Raw.Videos,$Raw.Output)
    if (@($letters -notmatch '\A[a-z]:\z').Count -or @($letters | Sort-Object -Unique).Count -ne 3) { return }
    return $Raw
}

function Reset-HomeComputer {
    $script:HomeEpoch++
    $script:DetailsRequested=$false
    $script:NextDetails=[datetime]::MinValue
    $View.HomeServices.Clear()
    $script:NextHomeCheck=[datetime]::MinValue
    $View.HomeState='checking'
    $pc=$Cfg.HomeComputer
    $Ui.ConfigureHome($pc.Projects,$pc.Videos,$pc.Output)
}

function Request-HomeServices([switch]$Force) {
    if (!$Cfg.HomeComputer -or ($script:DetailsWorker -and $script:DetailsEpoch -eq $script:HomeEpoch) -or $script:DetailsRequested) { return }
    if (!$Force -and (Get-Date) -lt $script:NextDetails) { return }
    $script:DetailsRequested=$true
    $View.HomeServices.Clear()
    if (!$script:HomeWorker) { $script:NextHomeCheck=[datetime]::MinValue }
    Publish-View
}

function Update-HomeServices {
    if ($script:DetailsWorker) {
        $done=$script:DetailsPending.IsCompleted
        $changed=$false
        if ($script:DetailsEpoch -eq $script:HomeEpoch -and $View.HomeState -eq 'online') {
            foreach ($key in 'review','hapi','code','ssh','projects','videos','output') {
                $value=$script:Details[$key]
                if (!$value -and !$done) { continue }
                if (!$value) { $value='unknown' }
                if ($View.HomeServices[$key] -ne $value) {
                    $View.HomeServices[$key]=$value
                    $changed=$true
                }
            }
        }
        if ($done) {
            try { $null=$script:DetailsWorker.EndInvoke($script:DetailsPending) } catch {}
            $script:DetailsWorker.Dispose()
            $script:DetailsWorker=$script:DetailsPending=$null
        }
        if ($changed) { Publish-View }
    }
    if (!$script:DetailsRequested -or $script:HomeWorker -or $script:DetailsWorker) { return }
    $script:DetailsRequested=$false
    if ($View.HomeState -ne 'online' -or !$Cfg.HomeComputer) { return }
    $script:NextDetails=(Get-Date).AddSeconds(15)
    $script:DetailsEpoch=$script:HomeEpoch
    $script:Details=[hashtable]::Synchronized(@{})
    try {
        $script:DetailsWorker=[powershell]::Create()
        $null=$script:DetailsWorker.AddScript('param($path,$pc,$states) . $path; Get-HomeServiceStates $pc $states').AddArgument(
            (Join-Path $AppDir 'probe.ps1')).AddArgument($Cfg.HomeComputer).AddArgument($script:Details)
        $script:DetailsPending=$script:DetailsWorker.BeginInvoke()
    } catch {
        if ($script:DetailsWorker) { $script:DetailsWorker.Dispose(); $script:DetailsWorker=$null }
        foreach ($key in 'review','hapi','code','ssh','projects','videos','output') { $View.HomeServices[$key]='unknown' }
        Publish-View
    }
}

function Update-HomeComputer {
    # A slow or sleeping peer never occupies the local health/recovery runspace.
    if ($script:HomeWorker) {
        if (!$script:HomePending.IsCompleted) { return }
        $state='unknown'
        try {
            $result=$script:HomeWorker.EndInvoke($script:HomePending)
            if ($result.Count -eq 1 -and $result[0] -in 'online','off','lost','local') { $state=[string]$result[0] }
        } catch { } finally {
            $script:HomeWorker.Dispose()
            $script:HomeWorker=$script:HomePending=$null
        }
        if ($script:HomeGeneration -eq $script:HomeEpoch -and $View.HomeState -ne $state) {
            $View.HomeState=$state
            $script:NextDetails=[datetime]::MinValue
            $View.HomeServices.Clear()
            Write-Log "home $state"
            Publish-View
        }
    }
    if (!$Cfg.HomeComputer -or (Get-Date) -lt $script:NextHomeCheck) { return }
    $script:NextHomeCheck=(Get-Date).AddSeconds(45)
    $script:HomeGeneration=$script:HomeEpoch
    try {
        $script:HomeWorker=[powershell]::Create()
        $null=$script:HomeWorker.AddScript('param($path,$pc) . $path; Get-HomeComputerState $pc').AddArgument(
            (Join-Path $AppDir 'probe.ps1')).AddArgument($Cfg.HomeComputer)
        $script:HomePending=$script:HomeWorker.BeginInvoke()
    } catch {
        if ($script:HomeWorker) { $script:HomeWorker.Dispose(); $script:HomeWorker=$null }
        $View.HomeState='unknown'
        Publish-View
    }
}

function Get-Config {
    $repo = Find-RepoRoot
    if (-not $repo) { $repo = $AppDir }
    $ws = ''

    $cfg = [ordered]@{
        RepoRoot                  = $repo
        Workspace                 = $ws
        Port                      = 13006
        NgrokApiPort              = 4040
        NgrokDomain               = ''
        AutoStart                 = $false
        AutoCheckUpdates          = $true
        DesktopCommanderAutoStart = $false
        DesktopCommanderPackage   = '@wonderwhy-er/desktop-commander@latest'
        PollMs                    = 4000
    }
    $companions = $null
    $j = $null

    if (Test-Path -LiteralPath $ConfigPath) {
        try {
            $j = (Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8) | ConvertFrom-Json
            if (!$j -or $j -isnot [pscustomobject] -or
                ($j.PSObject.Properties['Workspace'] -and
                ($j.Workspace -isnot [string] -or $j.Workspace -notmatch '^(?:[A-Za-z]:[\\/]|\\\\)'))) {
                throw 'Invalid saved workspace.'
            }
            foreach ($k in @($cfg.Keys)) {
                if ($null -ne $j.$k) { $cfg[$k] = $j.$k }
            }
            if ($j.PSObject.Properties['Companions'] -and $null -ne $j.Companions) {
                $companions = Resolve-CompanionConfig $j.Companions
            }
        } catch {
            Write-Log 'config parse failed'
            throw
        }
    }
    $cfg.Workspace = Resolve-GatewayWorkspace $cfg.RepoRoot $cfg.Workspace -IgnoreTray
    if (!(Test-Path -LiteralPath $ConfigPath) -and !$CaptureDirectory) {
        $text = $cfg | ConvertTo-Json
        [System.IO.File]::WriteAllText($ConfigPath, $text, (New-Object System.Text.UTF8Encoding($false)))
        Write-Log 'config.json created with defaults'
    }
    foreach ($key in 'Port','NgrokApiPort') {
        if ([int]$cfg[$key] -lt 1 -or [int]$cfg[$key] -gt 65535) { throw 'Invalid port' }
    }
    $cfg.PollMs = [math]::Max(1000,[int]$cfg.PollMs)
    $cfg.Companions = $companions
    $cfg.HomeComputer = Resolve-HomeComputer $j.HomeComputer
    return $cfg
}

$script:Cfg            = Get-Config
$script:View = [GemLatch.Snapshot]::new()
$AutoHotFile=Join-Path $Cfg.RepoRoot '.runtime\auto-hot-update'
$View.AutoHot=[IO.File]::Exists($AutoHotFile)
$script:View.Port = $Cfg.Port
$script:View.ApiPort = $Cfg.NgrokApiPort
$script:Ui = [GemLatch.TrayMenu]::new($false)
$script:Ui.ConfigureCompanions((New-CompanionUiConfig $Cfg.Companions))
Reset-HomeComputer
$ThemeFile = Join-Path $AppDir 'appearance.txt'

function Set-ProbeView($Result) {
    $View.HotReady=[bool]$Result.HotReady
    foreach ($key in 'Gateway','Tunnel','Remote','Version','Tools','Processes','CanCopy','HasLog') {
        $script:View.$key = $Result.$key
    }
    $script:View.CompanionStates.Clear()
    if ($Result.PSObject.Properties['CompanionStates'] -and $Result.CompanionStates) {
        foreach ($entry in $Result.CompanionStates.GetEnumerator()) {
            $script:View.CompanionStates[[string]$entry.Key] = [string]$entry.Value
        }
    }
    $script:View.CompanionHints.Clear()
    if ($Result.PSObject.Properties['CompanionHints'] -and $Result.CompanionHints) {
        foreach ($entry in $Result.CompanionHints.GetEnumerator()) {
            $script:View.CompanionHints[[string]$entry.Key] = [string]$entry.Value
        }
    }
    $script:View.Stamp = Get-Date -Format 'HH:mm:ss'
    $script:View.Refreshing = $false
    $script:Origin = $Result.Origin
}

if ($CaptureDirectory) {
    Set-ProbeView (Get-TrayProbe $Cfg)
    if ($Cfg.HomeComputer) {
        $View.HomeState=Get-HomeComputerState $Cfg.HomeComputer
        if ($View.HomeState -eq 'online') { Get-HomeServiceStates $Cfg.HomeComputer $View.HomeServices }
    }
    $captureAssets = & (Join-Path $AppDir 'render-icons.ps1') -AssetsOnly -OutDir (Join-Path $CaptureDirectory '.icons')
    $logoFile = $captureAssets.States["$($View.Pair)-$($View.RemoteIcon)"]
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
            if ($Cfg.HomeComputer) {
                $sub=$menu.Items['home'].DropDown
                $sub.Size=$sub.GetPreferredSize([Drawing.Size]::Empty)
                $bmp=$Ui.CaptureMenu($sub)
                $bmp.Save((Join-Path $CaptureDirectory "home-$mode-$dpi.png"),[Drawing.Imaging.ImageFormat]::Png)
                $bmp.Dispose()
            }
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

$script:PairRetry = @{}
$script:TunnelRetry = @{}
$script:RemoteRetry = @{}
$script:LastAttempt = $script:DcLastAttempt = [datetime]::MinValue
$script:SuppressAuto = $script:DcSuppressAuto = [bool]$AfterUpdate
$script:GuardPair=$script:GuardRemote=$null
if ($ResumeGuards -and !$AfterUpdate) {
    $script:GuardPair=$ResumeGuards[0] -eq '1'
    $script:GuardRemote=$ResumeGuards[1] -eq '1'
}
$script:LastTick=[datetime]::MinValue
$script:ResumeUntil=[datetime]::MinValue
$script:Incident=@{}
$script:NextCheck=(Get-Date).AddSeconds(25)
$script:CheckFailures=0
$script:ReadyTag=''
$script:ReleaseJob=$null
$script:Installing=$script:RestartTray=$false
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
        return ($Job.PS.InvocationStateInfo.State -eq 'Completed' -and $Job.PS.Streams.Error.Count -eq 0)
    } catch { return $false }
    finally { Close-ScriptJob $Job }
}

function Start-GemLatch([switch]$Recover) {
    $scriptPath = Join-Path $script:Cfg.RepoRoot 'scripts\start.ps1'
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        Write-Log 'start aborted: missing file'
        return $false
    }

    $params = @{ RedactUrl = $true; Workspace = [string]$script:Cfg.Workspace; Port = [int]$script:Cfg.Port; Hot=$true }
    $params.NgrokApiPort = [int]$script:Cfg.NgrokApiPort
    if ($Recover) { $params.Recover=$true; $params.Tunnel='ngrok' }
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
    if (-not (Test-Path -LiteralPath $workDir -PathType Container)) {
        Write-Log 'dc start aborted: workspace unavailable'
        return $false
    }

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

# One SVG generates the full-color sender and every two-service tray state.
$script:Assets = & (Join-Path $AppDir 'render-icons.ps1') -AssetsOnly -OutDir (Join-Path $AppDir '.icons')
$script:Icons = @{}
$sz = [Windows.Forms.SystemInformation]::SmallIconSize
$lines = @("time = $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')", "smallIcon = $($sz.Width)px")
foreach ($entry in $Assets.States.GetEnumerator()) {
    $icon = [Drawing.Icon]::new($entry.Value,$sz.Width,$sz.Height)
    $script:Icons[$entry.Key] = $icon
    $lines += "$([IO.Path]::GetFileName($entry.Value)) = ico:$($icon.Width)"
}
try { $lines | Set-Content -LiteralPath $CheckFile -Encoding UTF8 } catch { }
$script:Sender = $null
try { $script:Sender = New-GemLatchSender $Assets.Logo }
catch { Write-Log 'notification registration unavailable' }

# ---- 托盘 ----
$context = [System.Windows.Forms.ApplicationContext]::new()

$notify = [System.Windows.Forms.NotifyIcon]::new()
$notify.Icon    = $script:Icons['offline-off']
$notify.Text    = 'GemLatch：检测中'
$notify.Visible = $true


$Ui.Attach($notify)

# Runs in a separate PowerShell runspace. Re-read the task on each click:
# it may have been removed, disabled or replaced since the tray started.
function Invoke-LoginTask {
    param([string]$Entry, [ValidateSet('Read','Enable','Disable')][string]$Action,
          [string]$Name='GemLatch Tray')
    $ErrorActionPreference='Stop'
    $entryPath=(Get-Item -LiteralPath $Entry).FullName
    $exe="$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
    $user=$identity.Name
    $sid=$identity.User.Value
    function Test-LoginUser([string]$Account) {
        if (!$Account) { return $false }
        if ($Account -in $user,$sid) { return $true }
        # Task Scheduler can return a local account without its machine name.
        try { return [Security.Principal.NTAccount]::new($Account).Translate([Security.Principal.SecurityIdentifier]).Value -eq $sid }
        catch { return $false }
    }
    function Test-LoginTask($Item) {
        if ($Item.Actions.Count -ne 1 -or $Item.Triggers.Count -ne 1) { return $false }
        $command=$Item.Actions[0]
        $trigger=$Item.Triggers[0]
        if ($command.Execute -notin $exe,'powershell.exe','powershell' -or
            $command.Arguments -notmatch '(?i)(?:^|\s)-File\s+(?:"([^"]+)"|(\S+))\s*$') { return $false }
        $target=if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
        return $target -ieq $entryPath -and
            $trigger.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' -and $trigger.Enabled -and
            (Test-LoginUser $trigger.UserId) -and (Test-LoginUser $Item.Principal.UserId) -and
            $Item.Principal.LogonType -eq 'Interactive' -and $Item.Principal.RunLevel -eq 'Limited'
    }
    $tasks=@(Get-ScheduledTask)
    $owned=@($tasks | Where-Object { $_.Actions.Arguments -like '*gemlatch-tray.ps1*' -and (Test-LoginTask $_) })
    if ($owned.Count -gt 1) { return 'conflict' }
    $item=$owned[0]
    if (!$item) {
        if ($tasks | Where-Object { $_.TaskPath -eq '\' -and $_.TaskName -eq $Name }) { return 'conflict' }
        if ($Action -ne 'Enable') { return 'off' }
        $arguments='-NoLogo -NoProfile -NonInteractive -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "'+$entryPath+'"'
        $launch=New-ScheduledTaskAction -Execute $exe -Argument $arguments -WorkingDirectory (Split-Path -Parent $entryPath)
        $atLogin=New-ScheduledTaskTrigger -AtLogOn -User $user
        $account=New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
        $settings=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([timespan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable
        # Normal priority avoids starving the gateway during CPU-heavy logons.
        $settings.Priority=5
        $definition=New-ScheduledTask -Action $launch -Trigger $atLogin -Principal $account -Settings $settings -Description 'Start the GemLatch tray when this user signs in.'
        $item=Register-ScheduledTask -TaskName $Name -TaskPath '\' -InputObject $definition
    } elseif ($Action -eq 'Read') {
        if ($item.Settings.Enabled) { return 'on' }
        return 'off'
    } elseif ($Action -eq 'Enable' -and !$item.Settings.Enabled) {
        $item | Enable-ScheduledTask | Out-Null
    } elseif ($Action -eq 'Disable' -and $item.Settings.Enabled) {
        $item | Disable-ScheduledTask | Out-Null
    }
    $saved=Get-ScheduledTask -TaskPath $item.TaskPath -TaskName $item.TaskName
    if (!(Test-LoginTask $saved) -or $saved.Settings.Enabled -ne ($Action -eq 'Enable')) {
        throw 'Login task verification failed.'
    }
    if ($saved.Settings.Enabled) { return 'on' }
    return 'off'
}

function Start-LoginJob([string]$Action) {
    if ($script:LoginWorker) { return }
    $script:LoginWorker=[powershell]::Create()
    try {
        $entry=Join-Path $AppDir 'gemlatch-tray.ps1'
        $null=$LoginWorker.AddScript(${function:Invoke-LoginTask}.ToString()).AddArgument($entry).AddArgument($Action)
        $script:LoginPending=$LoginWorker.BeginInvoke()
        $View.LoginBusy=$true
        $View.LoginHint=if ($Action -eq 'Read') { '检测中…' } else { '设置中…' }
    } catch {
        $LoginWorker.Dispose()
        $script:LoginWorker=$null
        $View.LoginHint='点击重查'
        Write-Log 'login task unavailable'
    }
    Publish-View
}

function Update-LoginJob {
    if (!$script:LoginWorker -or !$script:LoginPending.IsCompleted) { return }
    try {
        $result=$LoginWorker.EndInvoke($LoginPending) | Select-Object -Last 1
        if ($result -eq 'conflict') {
            $View.LoginHint='任务冲突'
            Show-Notice '登录启动任务冲突' '请检查任务计划程序中的同名或重复任务。未覆盖现有任务。' Warning
        } elseif ($result -in 'on','off') {
            $View.Login=$result -eq 'on'
            $View.LoginHint=''
        } else { throw 'No task state' }
    } catch {
        $View.LoginHint='点击重查'
        Write-Log 'login task unavailable'
        Show-Notice '无法确认登录启动状态' '请检查任务计划程序和当前用户权限，然后点击登录启动重查。' Warning
    } finally {
        $LoginWorker.Dispose()
        $script:LoginWorker=$script:LoginPending=$null
        $View.LoginBusy=$false
        Publish-View
    }
}

function Sync-Guards {
    # A session override never changes startup policy or adopts an idle service.
    $View.GuardPair=!$SuppressAuto -and $(if ($null -eq $GuardPair) { $Cfg.AutoStart } else { $GuardPair })
    $View.GuardRemote=!$DcSuppressAuto -and $(if ($null -eq $GuardRemote) { $Cfg.DesktopCommanderAutoStart } else { $GuardRemote })
}

function Publish-View {
    Sync-Guards
    $icon = $Icons["$($View.Pair)-$($View.RemoteIcon)"]
    $Ui.Logo = $icon
    $Ui.Update($View)
    if ($icon -and $notify.Icon -ne $icon) { $notify.Icon = $icon }
    $notify.Text = $View.Tip
}

function Request-Probe {
    $script:NextHomeCheck = [datetime]::MinValue
    $script:NextPoll = [datetime]::MinValue
}

function Invoke-ServiceChange([string]$Command, [switch]$Recover) {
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
                $script:DcLastAttempt = Get-Date
                if (-not (Start-DesktopCommander)) { throw 'Remote start failed' }
            }
            $View.RemoteOperation = $verb.ToLowerInvariant()
            $View.Remote = if ($verb -eq 'Stop') { 'stopping' } else { 'starting' }
            $ok = $true
        } else {
            $script:SuppressAuto = $verb -eq 'Stop'
            if ($verb -eq 'Start') {
                $script:LastAttempt = Get-Date
                $script:AutomaticStart=[bool]$Recover
                $ok = Start-GemLatch -Recover:$Recover
            } else { $ok = Stop-GemLatch }
            if ($ok) {
                $View.Operation = $verb.ToLowerInvariant()
                $View.CanCopy = $false
                $View.Gateway = $View.Tunnel = if ($verb -eq 'Stop') { 'stopping' } else { 'starting' }
            }
        }
    } catch { Write-Log "$Command failed" }
    if ($ok -and !$Recover -and $verb -ne 'Stop') {
        if ($dc -and $null -eq $GuardRemote) { $script:GuardRemote=$true }
        if (!$dc -and $null -eq $GuardPair) { $script:GuardPair=$true }
    }
    if ($Recover) { Write-Log "recovery $Command" }
    elseif (-not $ok) { Show-Notice '操作失败' '请检查本机配置和托盘日志。' Warning }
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
            if (!$script:AutomaticStart) { Show-Notice '网关或隧道启动失败' '请检查配置、端口占用和隧道授权。' Warning }
        }
        Request-Probe
    }
}

# Require two missing observations. Brief network failures and a live process
# with inconclusive health are not evidence of an exit. Reset only after 1 min.
function Test-Recovery($State,[bool]$Missing,[bool]$Online,[datetime]$Now) {
    if ($Online) {
        if (!$State.Since) { $State.Since=$Now }
        if (($Now-$State.Since).TotalSeconds -ge 60) { $State.Attempts=0; $State.Next=$null }
    } else { $State.Since=$null }
    if (!$Missing) { $State.Misses=0; return $false }
    $State.Misses++
    if ($State.Misses -lt 2 -or ($State.Next -and $Now -lt $State.Next)) { return $false }
    $State.Misses=0
    $delay = @(15,30,60,120,240,900)[[Math]::Min(5,[int]$State.Attempts)]
    $State.Next=$Now.AddSeconds($delay)
    $State.Attempts=[Math]::Min(5,1+[int]$State.Attempts)
    return $true
}

# Keep the live menu immediate. Notifications follow a sustained outage,
# not individual transitions through connecting, lost and unverified.
function Update-Incident($State,[bool]$Bad,[datetime]$Now) {
    if ($Bad) {
        $State.ClearSince=$null
        if (!$State.Since) { $State.Since=$Now }
        if (!$State.Warned -and ($Now-$State.Since).TotalSeconds -ge 30) {
            $State.Warned=$true
            return 'warning'
        }
    } elseif ($State.Warned) {
        if (!$State.ClearSince) { $State.ClearSince=$Now }
        if (($Now-$State.ClearSince).TotalSeconds -ge 10) {
            $State.Clear()
            return 'restored'
        }
    } else { $State.Clear() }
}

function Resume-Monitor([datetime]$Now) {
    $script:HomeEpoch++
    $script:DetailsRequested=$false
    $script:NextDetails=[datetime]::MinValue
    $View.HomeServices.Clear()
    $script:NextHomeCheck=[datetime]::MinValue
    $View.HomeState='checking'
    # Discard a probe started before sleep. Never infer a missing process
    # from elapsed wall time or destroy a still-running agent's session.
    $script:Generation++
    $script:ResumeUntil=$Now.AddSeconds(45)
    $script:Incident=@{}
    foreach ($retry in $PairRetry,$TunnelRetry,$RemoteRetry) {
        if ($null -eq $retry) { continue }
        $retry.Misses=0
        $retry.Since=$null
    }
    if ($script:CheckFailures -and $script:RetryOnReconnect -and
        $script:NextCheck -gt $Now.AddSeconds(15)) { $script:NextCheck=$Now.AddSeconds(15) }
    $View.CanCopy=$false
    $View.Refreshing=$true
    $script:Origin=''
    $View.Gateway=$View.Tunnel=$View.Remote='checking'
    Write-Log 'monitor resumed'
    Publish-View
    Request-Probe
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
        $script:Previous = $state
    }
    if ($script:Confirming -or $script:Installing) { return }
    $now=Get-Date
    if ($null -eq $script:Incident) { $script:Incident=@{} }
    if (!$View.Operation -and !$View.RemoteOperation -and $now -ge $script:ResumeUntil) {
        $bad=$state -match 'lost|error|unknown|unverified|connecting|starting' -or
            ($View.GuardPair -and ($View.Gateway -eq 'off' -or $View.Tunnel -eq 'off')) -or
            ($View.GuardRemote -and $View.Remote -eq 'off')
        switch (Update-Incident $script:Incident $bad $now) {
            'warning' { Show-Notice 'GemLatch' $View.Tip Warning }
            'restored' { Show-Notice 'GemLatch' $View.Tip }
        }
    }
    # Retry the failed half independently. A flapping tunnel must not
    # leave a newly exited gateway waiting for the tunnel's backoff.
    if (!$View.Operation -and $View.GuardPair) {
        $gatewayDue=Test-Recovery $PairRetry ($View.Gateway -eq 'off') ($View.Gateway -eq 'online') $now
        $tunnelMissing=$View.Gateway -eq 'online' -and $View.Tunnel -eq 'off'
        $tunnelDue=Test-Recovery $TunnelRetry $tunnelMissing ($View.Tunnel -eq 'online') $now
        if (($gatewayDue -or $tunnelDue) -and ($now-$LastAttempt).TotalSeconds -ge 10) {
            Invoke-ServiceChange 'groupStart' -Recover
        }
    }
    if (!$View.RemoteOperation -and $View.GuardRemote -and
        (Test-Recovery $RemoteRetry ($View.Remote -eq 'off') ($View.Remote -eq 'online') $now) -and
        ($now-$DcLastAttempt).TotalSeconds -ge 10) {
        Invoke-ServiceChange 'dcStart' -Recover
    }
}

$probeWorker = [powershell]::Create()
$script:Pending = $null

function Update-Tray {
    $now=Get-Date
    if ($Ui.TakeResume() -or ($script:LastTick -and $script:LastTick -ne [datetime]::MinValue -and
        ($now-$script:LastTick).TotalSeconds -gt 15)) { Resume-Monitor $now }
    $script:LastTick=$now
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
    $fast = $View.Operation -or $View.RemoteOperation -or $now -lt $script:ResumeUntil -or
        $View.Remote -in 'connecting','starting' -or $View.Tunnel -eq 'connecting'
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
        } elseif ($line -match '^\[\d\d-\d\d \d\d:\d\d:\d\d\] (?:state (?:[a-z]+ ){2}[a-z]+|home (?:online|off|local|lost|unknown)|tray started|config reloaded|(?:dc )?(?:start|stop) (?:launched|failed|error|aborted: missing file)|dc stop: terminated \d+/\d+ process\(es\)|companion [a-zA-Z0-9_-]+ (?:restart|task)|command [a-zA-Z0-9_:-]+ failed|monitor resumed|recovery (?:dc|group)Start|update (?:checked|failed [a-z]+)|probe failed|tick failed at \d+|login task unavailable|config parse failed)$') {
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

function Start-ReleaseJob([bool]$Install,[switch]$Inspect,[switch]$Automatic) {
    if ($script:ReleaseJob -or $script:Installing) { return }
    $root = Split-Path -Parent (Split-Path -Parent $AppDir)
    if ($root -ine $Cfg.RepoRoot -or !(Test-Path -LiteralPath (Join-Path $root 'gemlatch.exe') -PathType Leaf)) {
        $View.UpdateLabel='仅支持便携版'
        $script:NextCheck=[datetime]::MaxValue
        Publish-View
        return
    }
    $progressState=[hashtable]::Synchronized(@{})
    $params=@{InstallRoot=$root; Action='Download'; ProgressState=$progressState}
    if ($Inspect) { $params.Action='Inspect' }
    if ($Install) {
        $hot=$View.HotReady -and $View.Gateway -eq 'online'
        if ($Automatic -and (!$hot -or !$View.AutoHot -or $View.Operation -or $View.RemoteOperation)) { return }
        if ($View.Operation -or $View.RemoteOperation -or (!$hot -and ($View.Gateway -ne 'off' -or $View.Tunnel -ne 'off'))) {
            Show-Notice '请先停止网关和隧道' '安装不会强行断开现有连接。' Warning
            return
        }
        $script:Confirming=$true
        try { if (!$Automatic -and !$Ui.Confirm('update')) { return } }
        finally { $script:Confirming=$false }
        $params.Action=if ($hot) {'HotInstall'} else {'Install'}
        $params.ExpectedTag=$script:ReadyTag
    }
    if (!$Inspect) { $script:NextCheck=(Get-Date).AddHours(1) }
    $script:ReleaseJob=Start-ScriptJob (Join-Path $root 'scripts\update.ps1') $params
    $script:ReleaseJob | Add-Member NoteProperty Status $progressState
    $script:ReleaseJob | Add-Member NoteProperty Action $params.Action
    $script:ReleaseJob | Add-Member NoteProperty Automatic ([bool]$Automatic)
    $script:Installing=$Install
    $View.UpdateBusy=$true
    $View.UpdateHint=''
    $View.UpdateLabel=if ($Inspect) {'读取本地版本…'} elseif ($Install) {'正在安装…'} else {'正在检查更新…'}
    Publish-View
}

function Update-ReleaseJob {
    $job=$script:ReleaseJob
    if (!$job) {
        if ($script:AutoHotPending) {
            $script:AutoHotPending=$false
            if ($script:ReadyTag) { Start-ReleaseJob $true -Automatic }
            return
        }
        if ($Cfg.AutoCheckUpdates -and (Get-Date) -ge $script:NextCheck) { Start-ReleaseJob $false }
        return
    }
    $status=$job.Status
    if ($status.Current) { $View.InstalledTag=$status.Current }
    if (!$job.Handle.IsCompleted) {
        if (!$script:Installing -and $status.Latest) {
            $hint=if ($null -eq $status.Percent) { '核对清单' } elseif ($status.Percent -ge 100) { '校验中' } else { "$($status.Percent)%" }
            if ($View.UpdateHint -ne $hint) {
                $View.UpdateHint=$hint
                $View.UpdateLabel="下载 $($status.Latest)"
                $View.UpdateSummary="$($status.Latest) · $hint"
                Publish-View
            }
        }
        return
    }
    $inspect=$job.Action -eq 'Inspect'
    try {
        $release=$job.PS.EndInvoke($job.Handle) | Select-Object -Last 1
        if (!$release -or $job.PS.InvocationStateInfo.State -ne 'Completed' -or $job.PS.Streams.Error.Count) { throw 'Update check failed.' }
        if (!$inspect) {
            $script:NextCheck=(Get-Date).AddHours(12)
            $script:CheckFailures=0
            Write-Log 'update checked'
        }
        $previousTag=$script:ReadyTag
        $script:ReadyTag=[string]$release.Tag
        $View.LatestTag=$script:ReadyTag
        $View.UpdateSummary=$View.UpdateHint=''
        if ($release.Installed) {
            $script:HotRestart=$job.Action -eq 'HotInstall'
            $script:RestartTray=$true
            $timer.Stop()
            $context.ExitThread()
        } elseif ($release.Tag) {
            $View.UpdateLabel="安装 $($release.Tag)"
            $View.UpdateHint='已下载'
            $View.UpdateSummary="$($release.Tag) 已下载"
            if (!$inspect -and $View.AutoHot -and $View.HotReady -and $script:FailedHotTag -ne $release.Tag) {
                $script:AutoHotPending=$true
            } elseif (!$inspect -and $previousTag -ne $release.Tag) {
                Show-Notice 'GemLatch 更新已下载' '请在托盘设置中确认安装。'
            }
        } else {
            $View.UpdateLabel='检查更新'
            if ($inspect -and $status.Pending) { $View.UpdateSummary=$View.UpdateHint='缓存待核验' }
            elseif (!$inspect) { $View.UpdateHint='已是最新版' }
            if (!$inspect -and $status.WebFallback) { $View.UpdateHint='已是最新版 · 发布页核验' }
        }
    } catch {
        $labels=@{rollback='切换失败，已回退';proxy='代理不可用';limit='请求受限';timeout='请求超时';server='服务端异常';network='网络异常';
            disk='文件读写失败';busy='服务占用';validation='校验失败';homemenu='缺少家里电脑入口';unknown='检查失败'}
        $reason=[string]$status.Failure
        if (!$labels.ContainsKey($reason)) { $reason='unknown' }
        Write-Log "update failed $reason"
        if (!$inspect) {
            $script:RetryOnReconnect=$reason -in 'network','timeout','proxy'
            $delay=@(2,10,60)[[math]::Min(2,[int]$script:CheckFailures)]
            $script:CheckFailures=[math]::Min(2,1+[int]$script:CheckFailures)
            if ($reason -in 'limit','validation','disk','busy') { $delay=60 }
            if ($reason -eq 'homemenu') { $delay=720 }
            if ($job.Action -eq 'HotInstall' -and $reason -eq 'rollback') {
                $script:FailedHotTag=$script:ReadyTag
                $delay=720
            }
            $script:NextCheck=(Get-Date).AddMinutes($delay)
        }
        $View.UpdateHint=$labels[$reason]
        if ($script:ReadyTag -and $job.Action -eq 'HotInstall' -and $reason -eq 'busy') {
            $View.UpdateLabel="安装 $script:ReadyTag"
            $View.UpdateSummary='等待网关空闲'
            $View.UpdateHint='请求处理中，稍后重试'
        } elseif ($script:ReadyTag -and $reason -in 'network','timeout','proxy','server','limit') {
            $View.UpdateLabel="安装 $script:ReadyTag"
            $View.UpdateSummary="$script:ReadyTag 已缓存"
        } else {
            $View.UpdateLabel='重新检查更新'
            $View.UpdateSummary=$labels[$reason]
            $script:ReadyTag=$View.LatestTag=''
        }
        if ($script:Installing -and !($job.Automatic -and $reason -eq 'busy')) {
            Show-Notice '更新未完成' $labels[$reason] Warning
        }
    } finally {
        Close-ScriptJob $job
        $script:ReleaseJob=$null
        $script:Installing=$View.UpdateBusy=$false
        if (!$script:RestartTray) { Publish-View }
    }
}
function Invoke-CompanionCommand([string]$Action, [string]$Id) {
    if (-not $Cfg.Companions) { return }
    switch ($Action) {
        'open' {
            $svc = @($Cfg.Companions.Services) | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
            if ($svc -and $svc.Url -match '^https?://[^\s]+$') {
                Start-Process $svc.Url
            }
        }
        'restart' {
            $svc = @($Cfg.Companions.Services) | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
            if (-not $svc) { return }
            if ($svc.StopPortOnRestart -and $svc.Port -ge 1) {
                $listeners = @(Get-NetTCPConnection -LocalPort ([int]$svc.Port) -State Listen -ErrorAction SilentlyContinue |
                    Select-Object -ExpandProperty OwningProcess -Unique)
                foreach ($ownerPid in $listeners) {
                    if ($ownerPid -and $ownerPid -ne $PID) {
                        Stop-Process -Id $ownerPid -Force -ErrorAction SilentlyContinue
                    }
                }
            }
            $launched = $false
            if ($svc.RestartScript) {
                if (Test-Path -LiteralPath $svc.RestartScript -PathType Leaf) {
                    Start-Process -FilePath "$PSHOME\powershell.exe" -WindowStyle Hidden -ArgumentList @(
                        '-NoProfile','-ExecutionPolicy','Bypass','-File',('"' + $svc.RestartScript + '"')
                    )
                    $launched = $true
                } else {
                    Show-Notice $svc.Name '重启脚本不存在，请检查本机配置。' Warning
                    return
                }
            }
            foreach ($taskName in @($svc.RestartTasks)) {
                Start-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
                $launched = $true
            }
            if ($launched) {
                Write-Log "companion $Id restart"
                Show-Notice $svc.Name '正在重启服务…'
                Request-Probe
            }
        }
        'task' {
            $task = @($Cfg.Companions.Tasks) | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
            if (-not $task) { return }
            if ($task.TaskName) {
                Start-ScheduledTask -TaskName $task.TaskName -ErrorAction Stop
            } elseif ($task.Script) {
                if (-not (Test-Path -LiteralPath $task.Script -PathType Leaf)) {
                    Show-Notice $task.Label '任务脚本不存在，请检查本机配置。' Warning
                    return
                }
                Start-Process -FilePath "$PSHOME\powershell.exe" -WindowStyle Hidden -ArgumentList @(
                    '-NoProfile','-ExecutionPolicy','Bypass','-File',('"' + $task.Script + '"')
                )
            } else { return }
            Write-Log "companion $Id task"
            Show-Notice $task.Label '已触发后台任务。'
            Request-Probe
        }
        'log' {
            $task = @($Cfg.Companions.Tasks) | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
            if (-not $task -or -not $task.LogDir) { return }
            $latest = if (Test-Path -LiteralPath $task.LogDir -PathType Container) {
                Get-ChildItem -LiteralPath $task.LogDir -Filter $task.LogFilter -File -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTime -Descending | Select-Object -First 1
            } else { $null }
            if ($latest) { Start-Process notepad.exe ('"' + $latest.FullName + '"') }
            else { Show-Notice $task.Label '暂无日志文件。' Warning }
        }
        'folder' {
            $folder = @($Cfg.Companions.Folders) | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
            if (-not $folder) { return }
            if (Test-Path -LiteralPath $folder.Path -PathType Container) {
                Start-Process explorer.exe ('"' + $folder.Path + '"')
            } else {
                Show-Notice $folder.Label '目录不可用，请检查本机配置。' Warning
            }
        }
    }
}

function Invoke-HomeCommand([string]$Action) {
    $pc=$Cfg.HomeComputer
    if (!$pc) { return }
    switch ($Action) {
        review { Start-Process -FilePath ('https://'+$pc.DnsName+':8443/') }
        hapi { Start-Process -FilePath ('https://'+$pc.DnsName+'/') }
        code {
            $uri='vscode-remote://ssh-remote+'+$pc.SshAlias+'/'+$pc.ProjectPath.Replace('\','/')
            Start-Process -FilePath $pc.CodePath -ArgumentList @('--new-window','--folder-uri',$uri)
        }
        ssh {
            Start-Process -FilePath "$env:SystemRoot\System32\OpenSSH\ssh.exe" -WindowStyle Normal -ArgumentList @('-o','BatchMode=yes',$pc.SshAlias)
        }
        default {
            if ($Action -notin 'projects','videos','output') { return }
            $drive=$pc.$Action
            if (!(Test-HomeMapping $pc $drive)) {
                Show-Notice '共享盘未连接' "请检查 $drive 的家用电脑映射。" Warning
                return
            }
            Start-Process -FilePath "$env:SystemRoot\explorer.exe" -ArgumentList ($drive+'\')
        }
    }
}

function Invoke-TrayCommand([string]$Command) {
    if ($script:Installing) { return }
    switch -Regex ($Command) {
        '^home:(review|hapi|code|ssh|projects|videos|output)$' { Invoke-HomeCommand $Matches[1] }
        '^companion:(open|restart|task|log|folder):([a-zA-Z0-9_-]+)$' {
            Invoke-CompanionCommand $Matches[1] $Matches[2]
        }
        '^(group|dc)(Start|Stop|Restart)$' {
            if (-not $Command.EndsWith('Start')) {
                $script:Confirming = $true
                try { if (-not $Ui.Confirm($Command)) { return } }
                finally { $script:Confirming = $false }
            }
            $script:Incident=@{}
            if ($Command.StartsWith('dc')) { $script:RemoteRetry=@{} } else { $script:PairRetry=@{}; $script:TunnelRetry=@{} }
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
        '^refresh$' { $View.Refreshing=$true; Publish-View; Request-Probe; Request-HomeServices -Force
            $Ui.Root.Show($script:MenuAnchor) }
        '^reload$' {
            if ($View.Operation -or $View.RemoteOperation) { Show-Notice '正在启停服务' '请稍后重新加载配置。'; return }
            $script:Cfg = Get-Config
            $script:Generation++
            $View.Port=$Cfg.Port
            $View.ApiPort=$Cfg.NgrokApiPort
            $View.Gateway=$View.Tunnel=$View.Remote='checking'
            $View.CompanionStates.Clear()
            $View.CompanionHints.Clear()
            $View.CanCopy=$false
            $script:Origin=''
            $Ui.ConfigureCompanions((New-CompanionUiConfig $Cfg.Companions))
            Reset-HomeComputer
            Publish-View
            Request-Probe
            Write-Log 'config reloaded'
            Show-Notice '已重新加载配置' '正在刷新服务状态。'
        }
        '^guardPair$' {
            $script:GuardPair=!$View.GuardPair
            if ($GuardPair) { $script:SuppressAuto=$false }
            $script:PairRetry=@{}
            $script:TunnelRetry=@{}
            Publish-View
        }
        '^guardRemote$' {
            $script:GuardRemote=!$View.GuardRemote
            if ($GuardRemote) { $script:DcSuppressAuto=$false }
            $script:RemoteRetry=@{}
            Publish-View
        }
        '^login$' {
            if ($View.LoginHint) { Start-LoginJob Read }
            elseif ($View.Login) { Start-LoginJob Disable }
            else { Start-LoginJob Enable }
        }
        '^(dark|light|system)$' {
            [IO.File]::WriteAllText($ThemeFile,$Command)
            $Ui.Theme=$Command
            $Ui.Prepare()
        }
        '^autohot$' {
            if ($View.UpdateBusy) { return }
            if ($View.AutoHot) { [IO.File]::Delete($AutoHotFile) }
            else {
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $AutoHotFile))
                $stream=[IO.File]::Open($AutoHotFile,'CreateNew','Write','None')
                $stream.Dispose()
            }
            $View.AutoHot=[IO.File]::Exists($AutoHotFile)
            Publish-View
        }
        '^rescan$' { Start-ReleaseJob $false }
        '^update$' { Start-ReleaseJob ([bool]$script:ReadyTag) }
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
$Ui.Root.Items['home'].add_DropDownOpening({ Request-HomeServices })
$Ui.add_ActivatePanel({
    if ($View.Tunnel -eq 'online') { Open-Panel }
    else { Start-Process explorer.exe ('"'+$Cfg.RepoRoot+'"') }
})
$timer = [Windows.Forms.Timer]::new()
$timer.Interval = 180
$timer.add_Tick({
    try { if (!$Ui.Suspended) { Update-Tray; Update-LoginJob; Update-ReleaseJob; Update-HomeComputer; Update-HomeServices } }
    catch { Write-Log ('tick failed at {0}' -f $_.InvocationInfo.ScriptLineNumber) }
})
try {
    Write-Log 'tray started'
    Start-LoginJob Read
    Start-ReleaseJob $false -Inspect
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
    if ($script:HomeWorker) { $script:HomeWorker.Dispose() }
    if ($script:DetailsWorker) { $script:DetailsWorker.Dispose() }
    if ($script:LoginWorker) { $script:LoginWorker.Dispose() }
    $probeWorker.Dispose()
    $context.Dispose()
    $mutex.ReleaseMutex()
    $mutex.Dispose()
}

if ($script:RestartTray) {
    $launch=@('-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',('"'+(Join-Path $AppDir 'gemlatch-tray.ps1')+'"'))
    if (!$script:HotRestart) { $launch+='-AfterUpdate' }
    else { $launch+=@('-ResumeGuards',('{0}{1}' -f [int]$View.GuardPair,[int]$View.GuardRemote)) }
    Start-Process -FilePath "$PSHOME\powershell.exe" -WindowStyle Hidden -WorkingDirectory $AppDir -ArgumentList $launch
}
