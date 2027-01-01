#requires -Version 5.1
# Local fixtures only. No service commands, network calls, login tasks or real credentials.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'probe.ps1')
$tests = 0
function Assert-Equal($Actual,$Expected,[string]$Name) {
    if ($Actual -ne $Expected) { throw "Failed: $Name" }
    $script:tests++
}
$dir = (New-Item -ItemType Directory -Path (Join-Path $PSScriptRoot ("..\..\.runtime\tray-test-"+[guid]::NewGuid().ToString('N')))).FullName
$runtime = (New-Item -ItemType Directory -Path (Join-Path $dir '.runtime')).FullName
$command = 'node.exe "X:\some path\node_modules\@wonderwhy-er\desktop-commander\dist\index.js"'
Assert-Equal (Test-RemoteCommand "$command remote") $true 'Remote worker'
Assert-Equal (Test-RemoteCommand $command) $false 'stdio worker'
Assert-Equal (Test-RemoteCommand "$command remote --logout") $false 'utility'
Assert-Equal (Test-RemoteCommand 'node "X:\npm\bin\npx-cli.js" --yes @wonderwhy-er/desktop-commander@latest remote') $true 'launcher'
Assert-Equal (Test-RemoteCommand 'node desktop-commander\notes.js remote') $false 'unrelated node'
$worker = [pscustomobject]@{CommandLine="$command remote";CreationDate=(Get-Date).AddMinutes(-1)}
Assert-Equal (Get-RemoteState @() $dir) off 'no Remote'
Assert-Equal (Get-RemoteState @($worker) $dir) unverified 'worker alone'
$log = Join-Path $dir remote-mon.log
'2001-01-01T00:00:00Z  Device ready (device dummy)' | Set-Content $log -Encoding UTF8
Assert-Equal (Get-RemoteState @($worker) $dir) unverified 'previous run'
foreach ($case in @(
    @('Connecting to Remote MCP','connecting'),
    @('Connected to Remote MCP','connecting'),
    @('Channel subscribed','connecting'),
    @('Device ready (device demo)','online'),
    @('Channel closed','lost'),
    @('Desktop Commander Remote is connected','online'),
    @('Remote session expired','lost'),
    @('Device startup failed','error')
)) {
    ([datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')+'  '+$case[0]) | Add-Content $log -Encoding UTF8
    Assert-Equal (Get-RemoteState @($worker) $dir) $case[1] $case[0]
}
Assert-Equal (Get-RemoteState @($worker,$worker) $dir) unverified 'ambiguous workers'

$oldWorker=[pscustomobject]@{CommandLine="$command remote";CreationDate=(Get-Date).AddHours(-3)}
foreach ($minute in -14,2,-7) {
    $timestamp=[datetime]::UtcNow.AddMinutes($minute).ToString('yyyy-MM-ddTHH:mm:ssZ')
    "$timestamp  Device status set to online" | Set-Content $log -Encoding UTF8
    $expected=if ($minute -eq -7) { 'online' } else { 'unverified' }
    Assert-Equal (Get-RemoteState @($oldWorker) $dir) $expected "heartbeat age $minute"
}

# A single Remote session can include npx, a threadpool launcher and its worker.
$npx = [pscustomobject]@{ProcessId=10;CommandLine='node "X:\npm\bin\npx-cli.js" --yes desktop-commander remote'}
$launcher = [pscustomobject]@{ProcessId=20;CommandLine="$command remote";CreationDate=(Get-Date).AddMinutes(-3)}
$child = [pscustomobject]@{ProcessId=30;ParentProcessId=20;CommandLine="$command remote --desktop-commander-threadpool-launcher-pid=20";CreationDate=(Get-Date).AddMinutes(-1)}
$family = @($npx,$launcher,$child)
([datetime]::UtcNow.AddMinutes(-2).ToString('yyyy-MM-ddTHH:mm:ssZ')+'  Device status set to online') | Set-Content $log -Encoding UTF8
Assert-Equal (Get-RemoteState $family $dir) unverified 'heartbeat before worker startup'
$stamp = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
"$stamp  Device status set to online" | Add-Content $log -Encoding UTF8
Assert-Equal (Get-RemoteState $family $dir) online 'threadpool worker heartbeat'
Assert-Equal (Get-RemoteWorkers @($child,$launcher,$npx)).ProcessId 30 'worker before launcher'
Assert-Equal (Get-RemoteState ($family + $worker) $dir) unverified 'additional independent worker'
$child.ParentProcessId=25
Assert-Equal (Get-RemoteState $family $dir) unverified 'launcher argument disagrees with OS'
$child.ParentProcessId=20
function Get-NetTCPConnection($State,$OwningProcess) {
    if ($State -eq 'Established' -and $OwningProcess -eq $connectedId) {
        [pscustomobject]@{RemoteAddress=$peer}
    }
}
$connectedId=20
$peer='192.0.2.1'
Assert-Equal (Test-RemoteSocket $family) $false 'launcher socket cannot verify child'
$connectedId=30
Assert-Equal (Test-RemoteSocket $family) $true 'child socket'
$peer='127.0.0.1'
Assert-Equal (Test-RemoteSocket $family) $false 'local socket only'
Assert-Equal (Test-RemoteSocket @($npx)) $false 'npx alone'
"$stamp  Device status set to offline" | Add-Content $log -Encoding UTF8
Assert-Equal (Get-RemoteState $family $dir) lost 'offline supersedes heartbeat'

$cfg = @{Port=13006;NgrokApiPort=4040;RepoRoot=$dir;PollMs=4000;AutoStart=$false;DesktopCommanderAutoStart=$false}
$healthFixture = @{status='ok';version='1.2.3';tools=8}
$sessionFixture = @{status='online'}
$target = @{proto='https';public_url='https://fixture.invalid';config=@{addr='http://127.0.0.1:13006'}}
$others = @{proto='https';public_url='https://other.invalid';config=@{addr='http://127.0.0.1:9999'}}
$listFixture = @{tunnels=@($others,$target)}
function Read-LocalJson($Port,$Path) {
    switch ($Path) {
        'health' { $healthFixture }
        'api/status' { $sessionFixture }
        'api/tunnels' { $listFixture }
    }
}
function Get-Process {}
function Get-DesktopCommanderProcesses { if ($mockRemote) { $worker } }
function Test-RemoteSocket { return $socket }
$mockRemote=$false
function Test-RecordedProcess($Record,$Name) { $Name -eq $owned }
$owned = ''
$address = Join-Path $runtime 'current-mcp-url.txt'
('https://other.invalid/mcp/'+('a'*43)) | Set-Content $address
$mockRemote = $true
function Get-RemoteState { return 'online' }
$socket = $false
Assert-Equal (Get-TrayProbe $cfg).Remote unverified 'no live socket'
$socket = $true
Assert-Equal (Get-TrayProbe $cfg).Remote online 'ready worker with socket'
$mockRemote = $false
$result = Get-TrayProbe $cfg
Assert-Equal $result.Origin $target.public_url 'port selection'
Assert-Equal $result.CanCopy $false 'stale address'
('https://fixture.invalid/mcp/'+('a'*43)) | Set-Content $address
Assert-Equal (Get-TrayProbe $cfg).CanCopy $true 'matched address'
$sessionFixture.status='offline'
Assert-Equal (Get-TrayProbe $cfg).Tunnel lost 'disconnected agent'
$sessionFixture.status=''
Assert-Equal (Get-TrayProbe $cfg).Tunnel unverified 'no session proof'
$sessionFixture.status='online'
$healthFixture=$null
$owned='gemlatch'
$result=Get-TrayProbe $cfg
Assert-Equal $result.Gateway error 'unresponsive gateway'
Assert-Equal $result.Tunnel online 'independent tunnel'
Assert-Equal $result.CanCopy $false 'unhealthy gateway'
$target.config.addr='http://example127.0.0.1:13006'
Assert-Equal (Get-TrayProbe $cfg).Tunnel off 'foreign tunnel'
$owned='ngrok'
Assert-Equal (Get-TrayProbe $cfg).Tunnel lost 'missing binding'
$listFixture=$null
Assert-Equal (Get-TrayProbe $cfg).Tunnel error 'ngrok process without API'

# Load definitions only. The real entry point and the service scripts never run.
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
Add-Type -Path (Join-Path $PSScriptRoot 'TrayMenu.cs') -ReferencedAssemblies System.Drawing,System.Windows.Forms
$errors=$tokens=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'gemlatch-tray.ps1'),[ref]$tokens,[ref]$errors)
Assert-Equal $errors.Count 0 'PowerShell syntax'
$ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] },$false) |
    ForEach-Object { . ([scriptblock]::Create($_.Extent.Text)) }
$view=[GemLatch.Snapshot]::new()
$ui=[GemLatch.TrayMenu]::new($false)
$notify=@{}
$Icons=@{}
$StatusLog=Join-Path $dir 'tray-log.txt'
$AppDir=$dir
$probeWorker=[powershell]::Create()
$nextPoll=[datetime]::MinValue
$generation=1
$PairRetry=@{}
$TunnelRetry=@{}
$RemoteRetry=@{}
$LastAttempt=$DcLastAttempt=[datetime]::MinValue
function Start-GemLatch { $script:starts++; return $true }
function Stop-GemLatch { $script:stops++; return $true }
function Start-DesktopCommander { $script:dcStarts++; return $true }
function Stop-DesktopCommander { $script:dcStops++; return $true }
function Show-Notice {}
$starts=$stops=$dcStarts=$dcStops=0
"function Get-TrayProbe { [pscustomobject]@{Gateway='online';Tunnel='off';Remote='off';Processes=0;Tools=8;Version='0.8.1';CanCopy=0;HasLog=0} }" |
    Set-Content (Join-Path $dir 'probe.ps1')
try {
    foreach ($round in 1..2) {
        Request-Probe
        Update-Tray
        if (-not $script:Pending.AsyncWaitHandle.WaitOne(4000)) {throw 'probe timeout'}
        Update-Tray
        Assert-Equal $View.Gateway online 'async poll'
        Assert-Equal $View.Pair local 'partial connection'
    }
    $script:keySeen=''
    $ui.add_Command({param($key) $script:keySeen=$key})
    $ui.Root.Items['group'].PerformClick()
    Assert-Equal $script:keySeen groupStop 'button routing'
    $ui.Root.Items['private'].PerformClick()
    Assert-Equal $script:keySeen groupStop 'disabled copy'
    $restart=$ui.Root.Items['restart'].DropDown
    $restart.Items['groupRestart'].PerformClick()
    Assert-Equal $script:keySeen groupRestart 'restart gateway from submenu'
    $restart.Items['dcRestart'].PerformClick()
    Assert-Equal $script:keySeen dcRestart 'restart remote from submenu'
    foreach ($key in 'gateway','tunnel','remote') {
        Assert-Equal $ui.Root.Items[$key].Enabled $false "read-only $key"
        Assert-Equal ([string]::IsNullOrEmpty($ui.Root.Items[$key].AccessibleName)) $false "accessible $key"
    }
    foreach ($dpi in 96,120,144,192,240) {
        $ui.FixedDpi=$dpi
        $ui.Prepare()
        $preferred = $ui.Root.GetPreferredSize([Drawing.Size]::Empty)
        $ui.Root.Size = $preferred
        $pad = [int](12*$dpi/96)
        $first = $ui.Root.Items['gateway'].Bounds
        $last = $ui.Root.Items['exit'].Bounds
        Assert-Equal $first.Height ([int](28*$dpi/96)) "menu row at $dpi"
        Assert-Equal $ui.Root.Padding.Top $pad "top padding at $dpi"
        Assert-Equal $ui.Root.Padding.Bottom $pad "bottom padding at $dpi"
        # On shorter desktops, WinForms reserves space for scroll buttons.
        # The complete item stack still has to match the natural menu height.
        Assert-Equal ($last.Bottom-$first.Top) ($preferred.Height-2*$pad) "menu content at $dpi"
        if ($ui.Root.Height -lt $preferred.Height) {
            Assert-Equal $first.Top $ui.Root.DisplayRectangle.Top "first scrollable row at $dpi"
            Assert-Equal ($last.Bottom -gt $ui.Root.DisplayRectangle.Bottom) $true "scrollable exit at $dpi"
        } else {
            Assert-Equal $first.Top $pad "top inset at $dpi"
            Assert-Equal ($ui.Root.Height-$last.Bottom) $pad "bottom inset at $dpi"
        }
    }
    $ui.FixedDpi=0
    $ui.Prepare()
    $cfg.AutoStart=$cfg.DesktopCommanderAutoStart=$true
    Invoke-ServiceChange groupStop
    Invoke-ServiceChange dcStop
    $view.Operation=''
    $result.Gateway=$result.Remote=$result.Tunnel='off'
    Receive-Probe $result
    Assert-Equal $starts 0 'manual gateway stop suppression'
    Assert-Equal $dcStarts 0 'manual Remote stop suppression'
    Invoke-ServiceChange groupStart
    Invoke-ServiceChange dcStart
    Assert-Equal $starts 1 'gateway command'
    Assert-Equal $dcStarts 1 'Remote command'
    Assert-Equal $View.Gateway starting 'gateway transition'
    Assert-Equal $View.Remote starting 'Remote transition'
    Assert-Equal $ui.Root.Items['group'].Enabled $false 'busy guard'
    Assert-Equal $restart.Items['groupRestart'].Enabled $false 'gateway restart busy guard'
    Assert-Equal $restart.Items['dcRestart'].Enabled $false 'remote restart busy guard'
    $view.Operation=$view.RemoteOperation=''
    $LastAttempt=$DcLastAttempt=Get-Date
    Receive-Probe $result
    Assert-Equal $starts 1 'backoff'
    Assert-Equal $dcStarts 1 'Remote backoff'
    $LastAttempt=$DcLastAttempt=[datetime]::MinValue
    Receive-Probe $result
    Assert-Equal $starts 2 'auto recovery'
    Assert-Equal $dcStarts 2 'Remote auto recovery'
    $view.Operation=''
    $result.Gateway='online'
    $result.Remote='online'
    foreach ($resultState in 'connecting','lost','lost','unverified','error','online') {
        $result.Tunnel=$resultState
        Receive-Probe $result
    }
    Assert-Equal $starts 2 'network flap does not stop or restart a healthy peer'
    $PairRetry=@{}
    $TunnelRetry=@{}
    $LastAttempt=[datetime]::MinValue
    $result.Tunnel='off'
    Receive-Probe $result
    Assert-Equal $starts 2 'one miss is inconclusive'
    Receive-Probe $result
    Assert-Equal $starts 3 'tunnel recovered separately'
    # A tunnel in backoff must not suppress a different exited service.
    $view.Operation=''
    $TunnelRetry.Next=(Get-Date).AddMinutes(10)
    $LastAttempt=[datetime]::MinValue
    $result.Gateway='off'
    Receive-Probe $result
    Receive-Probe $result
    Assert-Equal $starts 4 'gateway recovery independent of tunnel cooldown'
    $view.Operation=''
    $clock=Get-Date
    $retry=@{}
    $count=0
    foreach ($sec in 0..600) {
        if (Test-Recovery $retry $true $false $clock.AddSeconds($sec)) { $count++ }
    }
    Assert-Equal $count 6 'bounded retries in 10 minutes'
    [void](Test-Recovery $retry $false $true $clock.AddSeconds(601))
    [void](Test-Recovery $retry $false $true $clock.AddSeconds(662))
    Assert-Equal $retry.Attempts 0 'sustained recovery resets backoff'
    $incident=@{}
    Assert-Equal (Update-Incident $incident $true $clock) $null 'transient hidden'
    Assert-Equal (Update-Incident $incident $false $clock.AddSeconds(20)) $null 'silent recovery'
    Assert-Equal (Update-Incident $incident $true $clock.AddSeconds(25)) $null 'new incident'
    Assert-Equal (Update-Incident $incident $true $clock.AddSeconds(55)) warning 'one warning'
    Assert-Equal (Update-Incident $incident $true $clock.AddSeconds(65)) $null 'no repeat'
    Assert-Equal (Update-Incident $incident $false $clock.AddSeconds(70)) $null 'not stable yet'
    Assert-Equal (Update-Incident $incident $false $clock.AddSeconds(80)) restored 'stable recovery'
    Assert-Equal (Update-Incident $incident $false $clock.AddSeconds(90)) $null 'no repeat recovery'
    $PairRetry.Misses=$RemoteRetry.Misses=1
    $View.CanCopy=$true
    $before=$Generation
    $CheckFailures=1
    $RetryOnReconnect=$true
    $NextCheck=$clock.AddMinutes(15)
    Resume-Monitor $clock
    Assert-Equal $NextCheck $clock.AddSeconds(15) 'check again after network recovery'
    Assert-Equal $Generation ($before+1) 'discard pre-sleep probe'
    Assert-Equal $PairRetry.Misses 0 'no assumed outage during standby'
    Assert-Equal $RemoteRetry.Misses 0 'no remote restart from stale observation'
    Assert-Equal $View.CanCopy $false 'no copying stale endpoint'
    Assert-Equal $NextPoll ([datetime]::MinValue) 'probe immediately on wake'
    $View.Operation=$View.RemoteOperation=''
    $View.Gateway=$View.Remote='online'
    $Cfg.DesktopCommanderAutoStart=$false
    $GuardRemote=$null
    Publish-View
    Assert-Equal $View.GuardRemote $false 'do not adopt unrelated worker'
    Invoke-TrayCommand guardRemote
    Assert-Equal $View.GuardRemote $true 'session-only opt in'
    Assert-Equal $Cfg.DesktopCommanderAutoStart $false 'no config changes'
    Invoke-TrayCommand guardRemote
    Assert-Equal $View.GuardRemote $false 'session-only opt out'
    $GuardRemote=$null
    Invoke-ServiceChange dcStart
    Assert-Equal $View.GuardRemote $true 'manual Remote start is guarded'
    $View.RemoteOperation=''
    Invoke-ServiceChange dcStop
    Assert-Equal $View.GuardRemote $false 'manual stop pauses guard'
    $View.RemoteOperation=''
    $View.Gateway=$View.Tunnel=$View.Remote='online'
    $View.InstalledTag='v0.8.3'
    $View.LatestTag='v0.8.4'
    $View.UpdateLabel='安装 v0.8.4'
    $View.UpdateHint='已下载'
    $View.UpdateSummary='v0.8.4 已下载'
    Publish-View
    $opts=$ui.Root.Items['options'].DropDown
    # Simulate only the scheduler boundary, including a failed write. Exercise
    # the actual asynchronous menu handler without registering a real task.
    function Invoke-LoginTask {
        param($Entry,$Action)
        if ($Action -eq 'Enable') { 'on' } else { 'off' }
    }
    function Finish-LoginTest {
        if (!$script:LoginPending.AsyncWaitHandle.WaitOne(15000)) { throw 'Login job timeout' }
        Update-LoginJob
    }
    $login=$opts.Items['login']
    Start-LoginJob Read
    Finish-LoginTest
    Assert-Equal $login.Enabled $true 'missing login task can be created'
    Assert-Equal $login.Hint '已关闭' 'absent task is not enabled'
    Invoke-TrayCommand login
    Assert-Equal $login.Enabled $false 'no duplicate registration while busy'
    Assert-Equal $login.Checked $false 'no optimistic success'
    Finish-LoginTest
    Assert-Equal $login.Checked $true 'confirmed enable'
    Assert-Equal $login.Hint '已开启' 'active login task label'
    Invoke-TrayCommand login
    Finish-LoginTest
    Assert-Equal $login.Checked $false 'confirmed disable'
    function Invoke-LoginTask { throw 'simulated permissions failure' }
    Invoke-TrayCommand login
    Finish-LoginTest
    Assert-Equal $login.Checked $false 'failed creation stays off'
    Assert-Equal $login.Hint '点击重查' 'failed check can be retried'
    function Invoke-LoginTask { param($Entry,$Action) if ($Action -eq 'Read') { 'off' } else { throw 'unexpected mutation' } }
    Invoke-TrayCommand login
    Finish-LoginTest
    Assert-Equal $login.Hint '已关闭' 'retry only checks state'
    Assert-Equal $opts.Items['rescan'].Available $true 'can still check with cached version'
    Assert-Equal $opts.Items['installed'].Hint 'v0.8.3' 'installed version'
    Assert-Equal $opts.Items['autohot'].Checked $false 'automatic update opt-in'
    $View.AutoHot=$View.HotReady=$View.UpdateBusy=$true
    Publish-View
    Assert-Equal $opts.Items['autohot'].Checked $true 'automatic update enabled'
    Assert-Equal $opts.Items['autohot'].Enabled $false 'locked during update'
    $View.AutoHot=$View.HotReady=$View.UpdateBusy=$false
    Publish-View
    Assert-Equal $ui.Root.Items['options'].Hint 'v0.8.4 已下载' 'visible on first level'
    foreach ($theme in 'dark','light') {
        $ui.Theme=$theme
        foreach ($dpi in 96,120,144,192,240) {
            $ui.FixedDpi=$dpi
            $ui.Prepare()
            foreach ($menu in $ui.Root,$opts) {
                $menu.Size=$menu.GetPreferredSize([Drawing.Size]::Empty)
                $shot=$ui.CaptureMenu($menu)
                try {
                    Assert-Equal ($shot.Width -gt $menu.Width) $true "render $theme $dpi"
                } finally { $shot.Dispose() }
            }
        }
    }
    $legacy = Join-Path $dir 'legacy.log'
    @('[12-20 19:00:00] state online online off','[12-20 19:00:01] start| https://example.invalid/mcp/demo','token=private','Device ready (device private)') | Set-Content $legacy
    Assert-Equal (Get-LogSummary $legacy $false) '[12-20 19:00:00] state online online off' 'legacy log filtering'
    Assert-Equal (Get-LogSummary $legacy $true) 'Remote  ·  已连接' 'Remote log filtering'
    $jobFile=Join-Path $dir 'stub.ps1'
    "Write-Host 'never-log-this'; throw 'never-log-this'" | Set-Content $jobFile
    $job=Start-ScriptJob $jobFile @{}
    Assert-Equal (Complete-ScriptJob $job) $false 'failed job'
    Assert-Equal ([IO.File]::ReadAllText($StatusLog) -match 'never-log-this') $false 'error redaction'

    # Optional companion services, tasks and folders (config-driven, default off).
    $companionLogs = (New-Item -ItemType Directory -Path (Join-Path $dir 'companion-logs')).FullName
    @(
        '[2026-12-29 09:00:12] [INFO] === Sync done: Cloned=0 Updated=1 ===',
        '[2026-12-29 14:02:06] [INFO] === Sync done: Cloned=0 Updated=0 ==='
    ) | Set-Content (Join-Path $companionLogs 'sync-2026-12-29.log') -Encoding UTF8

    $rawCompanions = @{
        MenuTitle = '本地扩展与工具'
        Services = @(
            @{
                Id='fb'; Name='FileBrowser 审片台'; ProbeType='http'; Port=8080; HealthPath='health'
                HealthJsonField='message'; HealthJsonValue='ok'; Url='https://example.invalid:8443/'
                OpenLabel='打开审片台 (FileBrowser)'; RestartLabel='重启 FileBrowser'; RestartScript='C:\demo\restart.ps1'
            },
            @{
                Id='hapi'; Name='HAPI (Codex)'; ProbeType='tcp'; Port=3006; Url='https://example.invalid/'
                OpenLabel='打开 HAPI (Codex)'; RestartLabel='重启 HAPI'; RestartTasks=@('Demo-Hapi'); StopPortOnRestart=$true
            },
            @{
                Id='bad url'; Name='Ignored Bad Id'; ProbeType='http'; Port=8081
            },
            @{
                Id='badport'; Name='Ignored Bad Port'; ProbeType='http'; Port=99999
            },
            @{
                Id='unsafeurl'; Name='Safe Probe Only'; ProbeType='http'; Port=8082; Url='javascript:alert(1)'; RestartScript='C:\demo\evil.exe'
            }
        )
        Tasks = @(
            @{
                Id='sync'; Label='立即同步 GitHub 仓库'; TaskName='Demo-Sync'; LogDir=$companionLogs
                LogFilter='sync-*.log'; LogLabel='查看 GitHub 同步日志'
                DonePattern='\[(\d{4}-\d{2}-\d{2} (\d{2}:\d{2})):\d{2}\] \[INFO\] === Sync done:'
                RunningHint='同步中'
            }
        )
        Folders = @(
            @{ Id='out'; Label='打开媒体产出目录'; Path=$dir }
        )
    } | ConvertTo-Json -Depth 6 | ConvertFrom-Json

    $resolved = Resolve-CompanionConfig $rawCompanions
    Assert-Equal $resolved.Services.Count 3 'companion valid services filtered'
    Assert-Equal $resolved.Services[2].Url '' 'companion rejects non-http url'
    Assert-Equal $resolved.Services[2].RestartScript '' 'companion rejects non-ps1 script'
    Assert-Equal $resolved.Tasks.Count 1 'companion task parsed'
    Assert-Equal $resolved.Folders.Count 1 'companion folder parsed'

    function Read-LocalHttpStatus($Port,$Path) {
        if ($Port -eq 8080 -and $Path -eq 'health') { [pscustomobject]@{StatusCode=200;Body='{"message":"ok"}'} }
        elseif ($Port -eq 8082) { [pscustomobject]@{StatusCode=500;Body='fail'} }
    }
    function Test-LocalTcpPort($Port,$TimeoutMs=250) { return ($Port -eq 3006) }
    function Get-ScheduledTask($TaskName) { [pscustomobject]@{State='Ready'} }

    Assert-Equal (Get-CompanionServiceState $resolved.Services[0]) online 'companion http json probe'
    Assert-Equal (Get-CompanionServiceState $resolved.Services[1]) online 'companion tcp probe'
    Assert-Equal (Get-CompanionServiceState $resolved.Services[2]) error 'companion http error probe'
    Assert-Equal (Get-CompanionTaskHint $resolved.Tasks[0]) '14:02' 'companion log hint'

    $cfgWithCompanions = @{
        Port=13006; NgrokApiPort=4040; RepoRoot=$dir; PollMs=4000; AutoStart=$false; DesktopCommanderAutoStart=$false
        Companions=$resolved
    }
    $probeWithCompanions = Get-TrayProbe $cfgWithCompanions
    Assert-Equal $probeWithCompanions.CompanionStates['fb'] online 'tray probe companion http'
    Assert-Equal $probeWithCompanions.CompanionStates['hapi'] online 'tray probe companion tcp'
    Assert-Equal $probeWithCompanions.CompanionHints['sync'] '14:02' 'tray probe companion hint'

    $ui.ConfigureCompanions((New-CompanionUiConfig $resolved))
    Set-ProbeView $probeWithCompanions
    $ui.Update($View)
    Assert-Equal $ui.Root.Items['companion:status:fb'].Enabled $false 'companion status row read-only'
    Assert-Equal $ui.Root.Items['companion:status:hapi'].Enabled $false 'companion tcp status row read-only'
    $sub = $ui.Root.Items['companionMenu'].DropDown
    $script:keySeen = ''
    $sub.Items['companion:open:fb'].PerformClick()
    Assert-Equal $script:keySeen 'companion:open:fb' 'companion open routing'
    $sub.Items['companion:restart:hapi'].PerformClick()
    Assert-Equal $script:keySeen 'companion:restart:hapi' 'companion restart routing'
    $sub.Items['companion:task:sync'].PerformClick()
    Assert-Equal $script:keySeen 'companion:task:sync' 'companion task routing'
    $sub.Items['companion:log:sync'].PerformClick()
    Assert-Equal $script:keySeen 'companion:log:sync' 'companion log routing'
    $sub.Items['companion:folder:out'].PerformClick()
    Assert-Equal $script:keySeen 'companion:folder:out' 'companion folder routing'
    foreach ($dpi in 96,120,144,192,240) {
        $ui.FixedDpi = $dpi
        $ui.Prepare()
        $ui.Root.Size = $ui.Root.GetPreferredSize([Drawing.Size]::Empty)
        $sub.PerformLayout()
        $sub.Size = $sub.GetPreferredSize([Drawing.Size]::Empty)
        foreach ($m in @($ui.Root,$sub)) {
            $bmp = $ui.CaptureMenu($m)
            $bmp.Dispose()
        }
    }
    # Pinned home computer. Never contact a real tailnet in this suite.
    Assert-Equal $ui.Root.Items['home'].Available $false 'home hidden by default'
    $fixture=@{NodeId='node123';Address='100.64.1.1';DnsName='demo.example.ts.net';SshAlias='demo';
        CodePath='X:\Tools\Code.exe';ProjectPath='E:\Projects';Projects='P:';Videos='V:';Output='O:'}
    Assert-Equal (Resolve-HomeComputer $fixture).Projects 'P:' 'home config accepted'
    foreach ($bad in @(@{Address='127.0.0.1'},@{NodeId=''},@{DnsName='demo.example.ts.net/path'},
        @{SshAlias='-oOther'},@{CodePath='X:\Tools\cmd.exe'},@{ProjectPath='E:\..\Other'},@{Output='p:'})) {
        $invalid=$fixture.Clone()
        foreach ($key in $bad.Keys) { $invalid[$key]=$bad[$key] }
        Assert-Equal (Resolve-HomeComputer $invalid) $null 'invalid home config ignored'
    }
    $peer=@{ID='node123';Online=$true;DNSName='demo.example.ts.net.';TailscaleIPs=@('100.64.1.1')}
    $fake=@{BackendState='Running';Self=@{Online=$true};Peer=@{matched=$peer}}
    $pong='pong from demo'
    function Invoke-HomeTailscale($Arguments) {
        if ($Arguments -eq 'status --json') { return ($fake|ConvertTo-Json -Depth 8 -Compress) }
        if ($Arguments -eq 'ping --c 1 --timeout 3s --until-direct=false 100.64.1.1') { return $pong }
    }
    Assert-Equal (Get-HomeComputerState $fixture) online 'live peer reply'
    $pong=''
    Assert-Equal (Get-HomeComputerState $fixture) lost 'peer flagged online without reply'
    $peer.Online=$false
    Assert-Equal (Get-HomeComputerState $fixture) off 'peer offline'
    $peer.ID='different'
    Assert-Equal (Get-HomeComputerState $fixture) unknown 'ignore similar device'
    $fake.Self.Online=$false
    Assert-Equal (Get-HomeComputerState $fixture) local 'laptop disconnected'
    $ui.ConfigureHome('P:','V:','O:')
    $homeRow=$ui.Root.Items['home']
    Assert-Equal $homeRow.Available $true 'home visible with companions'
    foreach ($state in 'online','off','lost','unknown','local','checking') {
        $view.HomeState=$state
        $ui.Update($view)
        Assert-Equal $homeRow.Hint ([GemLatch.Snapshot]::HomeLabel($state)) 'home status'
        Assert-Equal $homeRow.Enabled $true 'home shortcuts always available'
    }
    $homeMenu=$homeRow.DropDown
    $view.HomeState='online'
    $view.HomeServices['review']='online'
    $view.HomeServices['hapi']='blocked'
    $view.HomeServices['ssh']='online'
    $view.HomeServices['code']='folder'
    $view.HomeServices['projects']='online'
    $view.HomeServices['videos']='missing'
    $view.HomeServices['output']='lost'
    $ui.Update($view)
    foreach ($example in @(@('review','页面正常'),@('hapi','需要认证'),@('ssh','免密可用'),
        @('code','目录不可用'),@('projects','可访问'),@('videos','未映射'),@('output','不可达'))) {
        Assert-Equal $homeMenu.Items['home:'+$example[0]].Hint $example[1] 'independent service states'
    }
    $view.HomeState='local'
    $ui.Update($view)
    Assert-Equal $homeMenu.Items['home:ssh'].Hint '本机未连接' 'stale SSH success suppressed'
    $view.HomeState='online'
    $ui.Update($view)
    function Invoke-HomeProcess($exe,$Arguments,$Timeout) { return $script:fixtureReply }
    function Test-HomeMapping($pc,$Drive) { return ($Drive -ne 'O:') }
    $script:fixtureReply="SSH_OK"
    Assert-Equal (Get-HomeSshState $fixture).ssh online 'authenticated SSH'
    Assert-Equal (Get-HomeSshState $fixture).code missing 'editor missing independently'
    $script:fixtureReply=''
    Assert-Equal (Get-HomeSshState $fixture).ssh lost 'no login response'
    Assert-Equal (Get-HomeDriveState $fixture 'P:') lost 'stale mapped drive'
    $script:fixtureReply='ROOT_OK'
    Assert-Equal (Get-HomeDriveState $fixture 'P:') online 'share responds'
    Assert-Equal (Get-HomeDriveState $fixture 'O:') missing 'unmapped drive'
    function Get-HomeWebState($Url,$Pattern) { if ($Url -like '*:8443/*') { return 'online' }; return 'error' }
    $states=@{}
    Get-HomeServiceStates $fixture $states
    Assert-Equal $states.review online 'review reached'
    Assert-Equal $states.hapi error 'HAPI independent of review'
    Assert-Equal $states.ssh lost 'SSH independent of web'
    foreach ($action in 'review','hapi','code','ssh','projects','videos','output') {
        $homeMenu.Items["home:$action"].PerformClick()
        Assert-Equal $script:keySeen "home:$action" 'home command routing'
    }
    foreach ($theme in 'light','dark') {
        $ui.Theme=$theme
        foreach ($dpi in 96,120,144,192,240) {
            $ui.FixedDpi=$dpi
            $ui.Prepare()
            foreach ($m in @($ui.Root,$homeMenu)) {
                $m.Size=$m.GetPreferredSize([Drawing.Size]::Empty)
                $shot=$ui.CaptureMenu($m)
                try { Assert-Equal ($shot.Width -gt $m.Width) $true "home $theme $dpi" }
                finally { $shot.Dispose() }
            }
        }
    }
    $ui.ConfigureHome('','','')
    Assert-Equal $homeRow.Available $false 'home reload cleanup'
    $ui.FixedDpi = 0
    $ui.ConfigureCompanions($null)
    Assert-Equal ($null -eq $ui.Root.Items['companionMenu']) $true 'companion reload cleanup'
    Assert-Equal ($null -eq $ui.Root.Items['companion:status:fb']) $true 'companion status cleanup'

    $companionLog = Join-Path $dir 'companion-tray.log'
    @('[12-29 14:00:00] companion fb restart','[12-29 14:00:01] companion sync task','secret=leak') | Set-Content $companionLog
    $filteredCompanion = @(Get-LogSummary $companionLog $false)
    Assert-Equal $filteredCompanion.Count 2 'companion safe log filtering'
} finally {
    $probeWorker.Dispose()
    $ui.Dispose()
}
"$tests checks passed"
