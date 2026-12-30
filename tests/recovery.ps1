#requires -Version 5.1
param([Parameter(Mandatory)][string]$Exe,[switch]$Hot)
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
$dir=Join-Path $repo ('.runtime\ha-'+[guid]::NewGuid().ToString('N'))
$bin=Join-Path $dir 'gemlatch.exe'
$runtime=Join-Path $dir '.runtime'
$expectedGateway=if ($Hot) { "$runtime\relay\gemlatch.exe" } else { $bin }
$scripts=Join-Path $dir 'scripts'
foreach ($folder in $runtime,$scripts) { [void][IO.Directory]::CreateDirectory($folder) }
Copy-Item -LiteralPath $Exe -Destination $bin
Copy-Item "$repo\allowlist.toml" $dir
Copy-Item "$repo\scripts\start.ps1","$repo\scripts\portable.ps1" $scripts
# An isolated, short-lived provider never contacts any public service.
Add-Type -TypeDefinition 'class FakeTunnel { static void Main(){ System.Threading.Thread.Sleep(1600); } }' -OutputAssembly "$dir\ngrok.exe" -OutputType ConsoleApplication
function Free-Port {
    $socket=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
    $socket.Start()
    try { $socket.LocalEndpoint.Port } finally { $socket.Stop() }
}
$port=Free-Port
$api=Free-Port
$env:GEMLATCH_NGROK_DOMAIN=''
$env:GEMINI_MCP_WORKSPACE=''
function Recover-Pair {
    try {
        & "$scripts\start.ps1" -Port $port -NgrokApiPort $api -Recover -Hot:$Hot -Tunnel ngrok -Workspace $dir *> $null
        throw 'Expected fake provider exit'
    } catch {
        if ($_.Exception.Message -notlike 'ngrok exited early*') { throw }
    }
    $s=Get-Content "$runtime\processes.json" -Raw | ConvertFrom-Json
    if ($s.Gateway.Executable -ine $expectedGateway -or $s.Tunnel.Executable -ine "$dir\ngrok.exe") { throw 'Unexpected process path' }
    $health=Invoke-RestMethod "http://127.0.0.1:$port/health" -Proxy $null -TimeoutSec 2
    if ($health.status -ne 'ok') { throw 'Gateway lost during agent outage' }
    return $s
}
function Close-Fixture($process) {
    if ($process -and $process.Path -and ((Split-Path -Parent $process.Path) -eq $dir -or $process.Path -eq $expectedGateway)) {
        $process.Kill()
        [void]$process.WaitForExit(2000)
    }
}
try {
    $first=Recover-Pair
    $second=Recover-Pair
    if ($first.Gateway.Id -ne $second.Gateway.Id -or $first.Tunnel.StartTimeUtcTicks -eq $second.Tunnel.StartTimeUtcTicks) { throw 'Unhealthy peer handling' }
    $before=(Get-FileHash "$runtime\secret.key").Hash
    if ($Hot) {
        . "$repo\scripts\tray\probe.ps1"
        $probe=Get-TrayProbe @{RepoRoot=$dir;Port=$port;NgrokApiPort=$api;Workspace=$dir}
        if (!$probe.HotReady) { throw 'Tray did not recognize relay' }
        $workers=@(Get-Process -Name gemlatch | Where-Object { $_.Path -like "$runtime\relay\worker-*\gemlatch.exe" })
        if ($workers.Count -ne 1) { throw 'Expected a single test worker' }
        $workers[0].Kill()
        if (!$workers[0].WaitForExit(5000)) { throw 'Worker still alive' }
        $recovered=$false
        foreach ($attempt in 1..40) {
            Start-Sleep -Milliseconds 200
            try {
                $check=Invoke-RestMethod "http://127.0.0.1:$port/health" -Proxy $null -TimeoutSec 2
                if ($check.status -eq 'ok') { $recovered=$true;break }
            } catch {}
        }
        if (!$recovered -or !(Test-RecordedProcess $first.Gateway 'gemlatch')) { throw 'Listener lost during worker restart' }
        Write-Output 'Tray recognized relay, worker crash recovered under original listener'
    }
    Close-Fixture (Get-Process -Id $first.Gateway.Id)
    if ($Hot) { Start-Sleep -Milliseconds 800 }
    $third=Recover-Pair
    if ($third.Gateway.StartTimeUtcTicks -eq $first.Gateway.StartTimeUtcTicks -or $before -ne (Get-FileHash "$runtime\secret.key").Hash) { throw 'Recovery changed key or failed' }
    Write-Output 'Real gateway exit recovered, tunnel restarted independently, secret preserved'
    . "$repo\scripts\tray\probe.ps1"
    $ast=[Management.Automation.Language.Parser]::ParseFile("$repo\scripts\tray\gemlatch-tray.ps1",[ref]$null,[ref]$null)
    $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Start-DesktopCommander','Stop-DesktopCommander'},$false) |
        ForEach-Object { . ([scriptblock]::Create($_.Extent.Text)) }
    $cfg=@{Workspace=$dir;RepoRoot=$dir;DesktopCommanderPackage='@wonderwhy-er/desktop-commander@latest'}
    $testNode=Join-Path $dir 'node.exe'
    Copy-Item -LiteralPath (Get-Command node.exe -CommandType Application | Select-Object -First 1).Source -Destination $testNode
    $npm=Join-Path $dir 'node_modules\npm\bin'
    [void][IO.Directory]::CreateDirectory($npm)
    [IO.File]::WriteAllText("$npm\npx-cli.js",'setInterval(()=>{},1000)')
    $env:Path=$dir+';'+$env:Path
    if ((Get-Command node.exe -CommandType Application | Select-Object -First 1).Source -ine $testNode) { throw 'Unisolated node' }
    function Write-Log {}
    function Get-DesktopCommanderProcesses {
        Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
            Where-Object { $_.ExecutablePath -ieq $testNode -and (Test-RemoteCommand $_.CommandLine) }
    }
    foreach ($cycle in 1..2) {
        if (!(Start-DesktopCommander)) { throw 'Remote start' }
        Start-Sleep -Milliseconds 400
        $nodes=@(Get-DesktopCommanderProcesses)
        if ($nodes.Count -ne 1 -or (Start-DesktopCommander)) { throw 'Duplicate or missing worker' }
        if ((Get-RemoteState $nodes $dir) -ne 'starting') { throw 'False online' }
        if ($cycle -eq 1) { Close-Fixture (Get-Process -Id $nodes[0].ProcessId) }
        elseif (!(Stop-DesktopCommander)) { throw 'Remote stop' }
        if (@(Get-DesktopCommanderProcesses).Count) { throw 'Remote still active' }
    }
    Write-Output 'Isolated node Remote launcher, duplicate suppression, exit, restart and stop passed'
} finally {
    Get-Process -Name gemlatch,ngrok,node -ErrorAction SilentlyContinue | ForEach-Object { Close-Fixture $_ }
    if ($Hot) { Start-Sleep -Milliseconds 800 }
    if ((Split-Path -Parent $dir) -eq "$repo\.runtime" -and (Split-Path -Leaf $dir) -match '^ha-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
