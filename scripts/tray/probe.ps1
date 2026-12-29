#requires -Version 5.1
# Dot-sourced by the tray and the isolated probe runspace.
function Read-LocalJson([int]$Port, [string]$Path) {
    try {
        $request = [Net.HttpWebRequest]::Create("http://127.0.0.1:$Port/$Path")
        $request.Proxy = $null
        $request.AllowAutoRedirect = $false
        $request.Timeout = $request.ReadWriteTimeout = 1500
        $response = $request.GetResponse()
        try {
            if ([int]$response.StatusCode -ne 200) { return }
            $reader = [IO.StreamReader]::new($response.GetResponseStream())
            try { $reader.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop }
            finally { $reader.Dispose() }
        } finally { $response.Dispose() }
    } catch { }
}

function Get-DesktopCommanderProcesses {
    Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction Stop |
        Where-Object { Test-RemoteCommand $_.CommandLine }
}

# The ordinary stdio MCP server and the Remote child server are not Remote launchers.
function Test-RemoteCommand([string]$CommandLine) {
    $CommandLine -match '(?i)(?:[\\/]desktop-commander[\\/]dist[\\/]index\.js"?\s+"?remote"?|[\\/]npx-cli\.js"?\s+(?:--yes\s+)?\"?(?:@wonderwhy-er/)?desktop-commander(?:@[^\s"]+)?"?\s+"?remote"?)(?:\s|$)' -and
        $CommandLine -notmatch '(?:^|\s)--(?:logout|report|help)(?:\s|$)'
}

# Threadpool relaunches run "index.js remote" twice. Only collapse a pair
# when the child's launcher argument agrees with the OS process tree.
function Get-RemoteWorkers($Procs) {
    $nodes = @($Procs | Where-Object CommandLine -Match '[\\/]dist[\\/]index\.js')
    if ($nodes.Count -eq 2) {
        foreach ($child in $nodes) {
            if ($child.CommandLine -notmatch '(?:^|\s)"?--desktop-commander-threadpool-launcher-pid=(\d+)"?(?:\s|$)') { continue }
            $launcherId = $Matches[1]
            $parent = $nodes | Where-Object ProcessId -EQ $launcherId
            if ($parent -and $child.ParentProcessId -eq $launcherId -and
                $child.ProcessId -ne $launcherId -and $parent.CreationDate -and
                $child.CreationDate -ge $parent.CreationDate) {
                return $child
            }
        }
    }
    return $nodes
}

function Get-RemoteEvent([string]$Line) {
    switch -Regex ($Line) {
        '^Device ready \(device |^Desktop Commander Remote is connected$|^Device status set to online$' { return 'online' }
        '^Channel (closed|error|subscription timed out)|^Realtime channel is not open|^Remote session expired|^This device is now offline|^Marking device offline|^Device marked as offline|^Device status set to offline$' { return 'lost' }
        '^Device startup failed|^Channel joined but .*not ready|^Local MCP .*lost' { return 'error' }
        '^Starting MCP Device|^Connecting to Remote MCP|^Authenticating with Remote MCP|^Channel subscribed|^Channel subscription status: SUBSCRIBED' { return 'connecting' }
        '^Channel subscription status: (CHANNEL_ERROR|TIMED_OUT|CLOSED)' { return 'lost' }
    }
}

function Get-RemoteState($Procs, [string]$Directory) {
    if ($Procs.Count -eq 0) { return 'off' }
    $workers = @(Get-RemoteWorkers $Procs)
    if ($workers.Count -eq 0) {
        if ((Get-Date) - $Procs[0].CreationDate -gt [timespan]::FromSeconds(90)) { return 'unverified' }
        return 'starting'
    }
    # Device logs have UTC seconds, no PID. Never assign an event to multiple workers.
    if ($workers.Count -ne 1 -or -not $workers[0].CreationDate) { return 'unverified' }
    $started = $workers[0].CreationDate.ToUniversalTime()
    $since = $started.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $files = @(Get-ChildItem -LiteralPath $Directory -Filter 'remote-???.log' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTimeUtc -ge $started } | Sort-Object LastWriteTimeUtc -Descending)
    foreach ($file in $files) {
        $lines = @(Get-Content -LiteralPath $file.FullName -Tail 300 -Encoding UTF8 -ErrorAction SilentlyContinue)
        for ($i = $lines.Count - 1; $i -ge 0; $i--) {
            $line = $lines[$i]
            if ($line.Length -lt 23 -or $line[19] -ne 'Z') { continue }
            if ($line.Substring(0,20) -lt $since) { break }
            $event = Get-RemoteEvent $line.Substring(22)
            if ($event -eq 'online') {
                # Device heartbeats normally arrive every five minutes. One missed
                # beat is tolerated, but an unrelated open socket cannot renew it.
                $stamp=[datetime]::MinValue
                if (![datetime]::TryParseExact($line.Substring(0,20),'yyyy-MM-ddTHH:mm:ssZ',
                    [Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind,[ref]$stamp)) { return 'unverified' }
                $age=([datetime]::UtcNow-$stamp.ToUniversalTime()).TotalSeconds
                if ($age -gt 720 -or $age -lt -30) { return 'unverified' }
            }
            if ($event) { return $event }
        }
    }
    return 'unverified'
}

function Test-RecordedProcess($Record, [string]$Name) {
    if (-not $Record.Id) { return $false }
    $p = Get-Process -Id $Record.Id -ErrorAction SilentlyContinue
    return ($p -and $p.ProcessName -eq $Name -and $p.Path -eq $Record.Executable -and
        $p.StartTime.ToUniversalTime().Ticks -eq $Record.StartTimeUtcTicks)
}

function Find-Tunnel($List, [int]$Port) {
    foreach ($t in $List.tunnels) {
        if ($t.proto -eq 'https' -and $t.config.addr -match "^(?:https?://)?(?:localhost|127\.0\.0\.1|\[::1\]):$Port/?$" -and
            $t.public_url -match '^https://[a-z0-9.-]+(?::\d{1,5})?/?$') {
            return $t.public_url.TrimEnd('/')
        }
    }
}

function Read-PrivateEndpoint([string]$Root, [string]$Origin) {
    if (-not $Origin) { return }
    try {
        $v = [IO.File]::ReadAllText((Join-Path $Root '.runtime\current-mcp-url.txt')).Trim()
        if ($v -match ('^' + [regex]::Escape($Origin) + '/mcp/[a-zA-Z0-9_-]{43}$')) { return $v }
    } catch { }
}

# A ready message is historical evidence. Require a live connection too.
function Test-RemoteSocket($Procs) {
    $workers = @(Get-RemoteWorkers $Procs)
    if ($workers.Count -ne 1 -or !$workers[0].ProcessId) { return $false }
    $sockets = Get-NetTCPConnection -State Established -OwningProcess $workers[0].ProcessId -ErrorAction SilentlyContinue
    return [bool]($sockets | Where-Object RemoteAddress -NotMatch '^(127\.|::1$|::ffff:127\.)' | Select-Object -First 1)
}

function Read-LocalHttpStatus([int]$Port, [string]$Path) {
    try {
        $cleanPath = if ($Path) { $Path.TrimStart('/') } else { '' }
        $request = [Net.HttpWebRequest]::Create("http://127.0.0.1:$Port/$cleanPath")
        $request.Proxy = $null
        $request.AllowAutoRedirect = $false
        $request.Timeout = $request.ReadWriteTimeout = 1500
        $response = $request.GetResponse()
        try {
            $reader = [IO.StreamReader]::new($response.GetResponseStream())
            try {
                [pscustomobject]@{
                    StatusCode = [int]$response.StatusCode
                    Body       = $reader.ReadToEnd()
                }
            } finally { $reader.Dispose() }
        } finally { $response.Dispose() }
    } catch { }
}

function Test-LocalTcpPort([int]$Port, [int]$TimeoutMs = 250) {
    $tcp = $null
    try {
        $tcp = [Net.Sockets.TcpClient]::new()
        $ar = $tcp.BeginConnect('127.0.0.1', $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) { return $false }
        $tcp.EndConnect($ar)
        return $true
    } catch { return $false }
    finally { if ($tcp) { $tcp.Dispose() } }
}

function Get-CompanionServiceState($Service) {
    $port = 0
    try { $port = [int]$Service.Port } catch { return 'off' }
    if ($port -lt 1 -or $port -gt 65535) { return 'off' }
    $probeType = if ($Service.ProbeType) { ([string]$Service.ProbeType).ToLowerInvariant() } else { 'http' }
    if ($probeType -eq 'tcp') {
        if (Test-LocalTcpPort $port) { return 'online' }
        return 'off'
    }
    $path = if ($Service.HealthPath) { [string]$Service.HealthPath } else { 'health' }
    $resp = Read-LocalHttpStatus $port $path
    if (-not $resp) { return 'off' }
    if ($resp.StatusCode -lt 200 -or $resp.StatusCode -ge 300) { return 'error' }
    if ($Service.HealthJsonField) {
        try {
            $json = $resp.Body | ConvertFrom-Json -ErrorAction Stop
            $field = [string]$Service.HealthJsonField
            if ($null -eq $json -or -not ($json.PSObject.Properties.Name -contains $field)) { return 'error' }
            $val = $json.$field
            if ($null -ne $Service.HealthJsonValue -and [string]$Service.HealthJsonValue -ne '') {
                if ([string]$val -eq [string]$Service.HealthJsonValue) { return 'online' }
                return 'error'
            }
            if ($val) { return 'online' }
            return 'error'
        } catch { return 'error' }
    }
    return 'online'
}

function Get-CompanionTaskHint($Task) {
    try {
        if ($Task.TaskName) {
            $st = Get-ScheduledTask -TaskName ([string]$Task.TaskName) -ErrorAction SilentlyContinue
            if ($st -and $st.State -eq 'Running') {
                if ($Task.RunningHint) { return [string]$Task.RunningHint }
                return '运行中'
            }
        }
        if ($Task.LogDir -and $Task.DonePattern -and (Test-Path -LiteralPath ([string]$Task.LogDir) -PathType Container)) {
            $filter = if ($Task.LogFilter) { [string]$Task.LogFilter } else { '*.log' }
            $latest = Get-ChildItem -LiteralPath ([string]$Task.LogDir) -Filter $filter -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($latest) {
                $lines = @(Get-Content -LiteralPath $latest.FullName -Tail 200 -Encoding UTF8 -ErrorAction SilentlyContinue)
                $rx = [regex]::new([string]$Task.DonePattern)
                for ($i = $lines.Count - 1; $i -ge 0; $i--) {
                    $m = $rx.Match($lines[$i])
                    if ($m.Success) {
                        if ($m.Groups.Count -ge 3 -and $m.Groups[2].Value) { return $m.Groups[2].Value }
                        if ($m.Groups.Count -ge 2 -and $m.Groups[1].Value) { return $m.Groups[1].Value }
                        return '已完成'
                    }
                }
            }
        }
    } catch { }
    return ''
}

function Get-TrayProbe($Config) {
    $runtime = Join-Path $Config.RepoRoot '.runtime'
    $ledger = $null
    try { $ledger = [IO.File]::ReadAllText((Join-Path $runtime 'processes.json')) | ConvertFrom-Json -ErrorAction Stop } catch { }
    $result = [ordered]@{ Gateway='off'; Tunnel='off'; Remote='unknown'; Version=''; Tools=0; Processes=0; Origin=''; CanCopy=$false; HasLog=$false; CompanionStates=@{}; CompanionHints=@{} }
    $health = Read-LocalJson $Config.Port 'health'
    if ($health.status -eq 'ok' -and $health.version -match '^\d+\.\d+\.\d+[-+.a-zA-Z0-9]*$' -and $health.tools -match '^\d+$') {
        $result.Gateway = 'online'
        $result.Version = $health.version
        $result.Tools = [int]$health.tools
    } elseif ($health -or (Test-RecordedProcess $ledger.Gateway 'gemlatch')) {
        $result.Gateway = 'error'
    } elseif (Get-Process -Name gemlatch -ErrorAction SilentlyContinue) {
        $matchesPort = "(?:^|\s)--port(?:=|\s+)" + $Config.Port + "(?:\s|$)"
        try {
            if (Get-CimInstance Win32_Process -Filter "Name='gemlatch.exe'" -ErrorAction Stop |
                Where-Object CommandLine -Match $matchesPort) { $result.Gateway = 'error' }
        } catch { $result.Gateway = 'unknown' }
    }
    $tunnels = Read-LocalJson $Config.NgrokApiPort 'api/tunnels'
    $origin = Find-Tunnel $tunnels $Config.Port
    if ($origin) {
        $session = Read-LocalJson $Config.NgrokApiPort 'api/status'
        if ($session.status -eq 'online') {
            $result.Tunnel = 'online'
            $result.Origin = $origin
            $result.CanCopy = $result.Gateway -eq 'online' -and [bool](Read-PrivateEndpoint $Config.RepoRoot $origin)
        } elseif ($session.status -in 'connecting','reconnecting') { $result.Tunnel = 'connecting' }
        elseif ($session.status -in 'offline','disconnected','error') { $result.Tunnel = 'lost' }
        else { $result.Tunnel = 'unverified' }
    } elseif (Test-RecordedProcess $ledger.Tunnel 'ngrok') {
        $result.Tunnel = if ($tunnels) { 'lost' } else { 'error' }
    }
    try {
        $procs = @(Get-DesktopCommanderProcesses)
        $result.Processes = $procs.Count
        $result.Remote = Get-RemoteState $procs (Join-Path $HOME '.desktop-commander-device')
        if ($result.Remote -eq 'online' -and -not (Test-RemoteSocket $procs)) {
            $result.Remote = 'unverified'
        }
    } catch { $result.Remote = 'unknown' }
    $result.HasLog = (Test-Path -LiteralPath (Join-Path $runtime 'desktop-commander.stdout.log')) -or
        (Test-Path -LiteralPath (Join-Path $runtime 'desktop-commander.stderr.log'))
    if ($Config.Companions) {
        foreach ($svc in @($Config.Companions.Services)) {
            if ($svc -and $svc.Id) {
                $result.CompanionStates[[string]$svc.Id] = Get-CompanionServiceState $svc
            }
        }
        foreach ($task in @($Config.Companions.Tasks)) {
            if ($task -and $task.Id) {
                $result.CompanionHints[[string]$task.Id] = Get-CompanionTaskHint $task
            }
        }
    }
    [pscustomobject]$result
}
