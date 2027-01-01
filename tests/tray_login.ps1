#requires -Version 5.1
# Explicit Windows integration test. Uses a unique current-user task and a
# disposable marker script. Never runs the real tray or controls any service.
[CmdletBinding()]
param([switch]$RunSchedulerTest)
if (!$RunSchedulerTest) { throw 'Pass -RunSchedulerTest to exercise Windows Task Scheduler.' }
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
$ast=[Management.Automation.Language.Parser]::ParseFile("$repo\scripts\tray\gemlatch-tray.ps1",[ref]$null,[ref]$null)
$node=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-LoginTask'},$false)
. ([scriptblock]::Create($node.Extent.Text))

$id=[guid]::NewGuid().ToString('N')
$name="GemLatch Tray Test $id"
$dir=Join-Path $repo ".runtime\login test $id"
$entry=Join-Path $dir 'gemlatch-tray.ps1'
$marker=Join-Path $dir 'started.txt'
[void][IO.Directory]::CreateDirectory($dir)
[IO.File]::WriteAllText($entry,'[IO.File]::WriteAllText("$PSScriptRoot\started.txt","ok")')
function Check-Login([string]$Action,[string]$Expected) {
    $state=Invoke-LoginTask $entry $Action $name
    if ($state -ne $Expected) { throw "Unexpected response for $Action (expected $Expected)" }
    "Login task $Action -> $state"
}
try {
    Check-Login Read off
    Check-Login Enable on
    $task=Get-ScheduledTask -TaskName $name -TaskPath '\'
    if ($task.Actions.WorkingDirectory -ne $dir -or $task.Settings.Priority -ne 5 -or
        $task.Settings.DisallowStartIfOnBatteries -or $task.Settings.StopIfGoingOnBatteries -or
        $task.Settings.MultipleInstances -ne 'IgnoreNew' -or $task.Settings.ExecutionTimeLimit -ne 'PT0S') {
        throw 'Incorrect login task settings'
    }
    $task | Start-ScheduledTask
    for ($i=0;$i -lt 300 -and ![IO.File]::Exists($marker);$i++) { Start-Sleep -Milliseconds 100 }
    if ([IO.File]::ReadAllText($marker) -ne 'ok') { throw 'Login action did not start' }
    Check-Login Enable on
    Check-Login Disable off
    Check-Login Read off
    Check-Login Enable on
    $other=Join-Path $dir 'another installation'
    [void][IO.Directory]::CreateDirectory($other)
    $otherEntry=Join-Path $other 'gemlatch-tray.ps1'
    Copy-Item -LiteralPath $entry -Destination $otherEntry
    if ((Invoke-LoginTask $otherEntry Enable $name) -ne 'conflict') { throw 'Name conflict missed' }
    Check-Login Read on
    $task=Get-ScheduledTask -TaskName $name -TaskPath '\'
    if ($task.Actions.WorkingDirectory -ne $dir) { throw 'Wrong installation' }
    'Logon action, reuse, battery settings and collision protection passed'
} finally {
    $task=Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
    if ($task) {
        if ($task.Actions.Count -ne 1 -or $task.Actions.WorkingDirectory -ne $dir -or
            !$task.Actions[0].Arguments.EndsWith(('"'+$entry+'"'))) { throw 'Fixture task changed' }
        $task | Unregister-ScheduledTask -Confirm:$false
    }
    if ((Resolve-Path -LiteralPath $dir).ProviderPath -eq "$repo\.runtime\login test $id" -and
        !((Get-Item -LiteralPath $dir).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
