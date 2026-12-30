#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Download','Install','HotInstall','Repair','Inspect')][string]$Action='Download',
    [string]$InstallRoot,
    [string]$ExpectedTag,
    [System.Collections.IDictionary]$ProgressState
)
$ErrorActionPreference='Stop'
if (!('GemLatch.ReleaseUpdate' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'ReleaseUpdate.cs') -ReferencedAssemblies System.Core,System.IO.Compression,System.Web.Extensions
}
if (!$InstallRoot) { $InstallRoot=Split-Path -Parent $PSScriptRoot }
$InstallRoot=(Resolve-Path -LiteralPath $InstallRoot).ProviderPath
$hot=$Action -eq 'HotInstall'
$install=$hot -or $Action -eq 'Install'
$locked=$false
$client=$null
$gate=[Threading.Mutex]::new($false,'Local\GemLatchGateway')
try {
    if ($install -or $Action -eq 'Repair') {
        if ($install) { [void][GemLatch.ReleaseUpdate]::ParseTag($ExpectedTag) }
        try { $locked=$gate.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked=$true }
        if (!$locked) { throw 'Gateway operation in progress.' }
        $ledger=Join-Path $InstallRoot '.runtime\processes.json'
        if ($hot) {
            $pair=[IO.File]::ReadAllText($ledger) | ConvertFrom-Json
            $relay=Join-Path $InstallRoot '.runtime\relay\gemlatch.exe'
            $record=$pair.Gateway
            $hostProcess=Get-Process -Id ([int]$record.Id) -ErrorAction Stop
            if ($pair.enable_delegate -or $pair.enable_web_lead -or $record.Executable -ine $relay -or
                $hostProcess.Path -ine $relay -or $hostProcess.StartTime.ToUniversalTime().Ticks -ne $record.StartTimeUtcTicks -or
                (Test-Path -LiteralPath (Join-Path $InstallRoot '.runtime\updates\pending'))) {
                throw 'Not a live relay installation.'
            }
        } elseif (Test-Path -LiteralPath $ledger) {
            $pair=[IO.File]::ReadAllText($ledger) | ConvertFrom-Json
            foreach ($entry in $pair.Gateway,$pair.Tunnel) {
                if ($entry -and (Get-Process -Id $entry.Id -ErrorAction SilentlyContinue)) { throw 'Stop the managed pair first.' }
            }
        }
        $exe=Join-Path $InstallRoot 'gemlatch.exe'
        foreach ($p in Get-Process -Name gemlatch -ErrorAction SilentlyContinue) {
            # A concurrent --version check can exit between enumeration and Path.
            $path=$p.Path
            if (!$path -and !(Get-Process -Id $p.Id -ErrorAction SilentlyContinue)) { continue }
            if (!$path -or $path -eq $exe) { throw 'Gateway still active.' }
        }
    }
    if ($Action -eq 'Repair') {
        [GemLatch.ReleaseUpdate]::Repair($InstallRoot)
        return
    }
    $client=[GemLatch.ReleaseUpdate]::new()
    if ($hot) { $client.RelayPid=$hostProcess.Id }
    $client.Progress=$ProgressState
    $tag=if ($Action -eq 'Inspect') { $client.Inspect($InstallRoot) } else { $client.Run($InstallRoot,$install,$ExpectedTag) }
    [pscustomobject]@{Tag=$tag;Installed=$install;Routes=$client.Routes.ToArray()}
} catch {
    $reason=if ($client) { [GemLatch.ReleaseUpdate]::Failure($_.Exception.GetBaseException()) } else { 'busy' }
    if ($null -ne $ProgressState) { $ProgressState['Failure']=$reason }
    throw "GemLatch update failed ($reason)."
} finally {
    if ($locked) { $gate.ReleaseMutex() }
    $gate.Dispose()
}
