#requires -Version 5.1
# Offline tests. No external network, service or user installation.
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
$root=Join-Path $repo ('.runtime\updater-'+[guid]::NewGuid().ToString('N'))
$cache=Join-Path $root '.runtime\updates'
[void][IO.Directory]::CreateDirectory($cache)
Add-Type -AssemblyName System.IO.Compression
Add-Type -Path "$repo\scripts\ReleaseUpdate.cs" -ReferencedAssemblies System.Core,System.IO.Compression,System.Web.Extensions
$engine=[GemLatch.ReleaseUpdate]
function Reject([scriptblock]$run) {
    try { & $run } catch { if ($_.Exception.GetBaseException() -isnot [IO.InvalidDataException] -and $_.Exception.GetBaseException() -isnot [IO.IOException]) {throw}; return }
    throw 'Rejected case accepted'
}
function Stub([string]$Path,[string]$Ver) {
    $name='Stub'+$Ver.Replace('.','')
    Add-Type -TypeDefinition "class $name {static void Main(){ System.Console.WriteLine(`"gemlatch $Ver`"); }}" -OutputAssembly $Path -OutputType ConsoleApplication
}
function Make-Zip([string]$Extra,[switch]$WithHome) {
    $buf=[IO.MemoryStream]::new()
    $zip=[IO.Compression.ZipArchive]::new($buf,'Create',$true)
    $files=$engine.GetField('Files',[Reflection.BindingFlags]'NonPublic,Static').GetValue($null)
    foreach ($name in @($files)+@('allowlist.toml',$Extra)) {
        if (!$name) { continue }
        $item=$zip.CreateEntry("gemlatch-v1.2.4-windows-x86_64/$name")
        $stream=$item.Open()
        $data=if ($name -eq 'gemlatch.exe') { [IO.File]::ReadAllBytes("$root\next.exe") } else { [Text.Encoding]::ASCII.GetBytes('after') }
        if ($WithHome -and $name -in 'scripts/tray/gemlatch-tray.ps1','scripts/tray/TrayMenu.cs','scripts/tray/probe.ps1') {
            $data=[IO.File]::ReadAllBytes("$repo\$name")
        }
        $stream.Write($data,0,$data.Length)
        $stream.Dispose()
    }
    $zip.Dispose()
    return ,$buf.ToArray()
}
$apply=$engine.GetMethod('Apply',[Reflection.BindingFlags]'NonPublic,Static')
function Apply-Zip([byte[]]$Bytes) {
    [void]$apply.Invoke($null,[object[]]@($root.psobject.BaseObject,$cache.psobject.BaseObject,'v1.2.4',$Bytes.psobject.BaseObject))
}
try {
    foreach ($tag in '1.2.3','v01.2.3','v1.2.3-beta','v1.2.3+build','v1.2.3.0') {
        Reject { $engine::ParseTag($tag) }
    }
    foreach ($url in 'http://release-assets.githubusercontent.com/d','https://foreign.invalid/d',
        'https://release-assets.githubusercontent.com.evil.invalid/d','https://name@objects.githubusercontent.com/d',
        'https://objects.githubusercontent.com:8080/d') { Reject { $engine::ValidateHop($url,$false) } }
    Reject { $engine::ValidateHop('https://api.github.com/repos/other/gemlatch/releases/latest',$true) }
    $latest=$engine.GetMethod('LatestTag',[Reflection.BindingFlags]'NonPublic,Static')
    foreach ($url in 'https://github.com/other/gemlatch/releases/tag/v1.2.4',
             'https://github.com/exfeitu/gemlatch/releases/tag/v1.2.4-rc',
             'https://github.com/exfeitu/gemlatch/releases/tag/v1.2.4?extra') {
        Reject { $latest.Invoke($null,@([uri]$url)) }
    }
    $webAsset=$engine.GetMethod('WebAsset',[Reflection.BindingFlags]'NonPublic,Static')
    $row='<li><a href="/exfeitu/gemlatch/releases/download/v1.2.4/SHA256SUMS.txt"></a><span>sha256:'+('a'*64)+'</span></li>'
    foreach ($html in ($row+$row),$row.Replace('sha256:','sha1:'),$row.Replace('v1.2.4','v1.2.3')) {
        Reject { $webAsset.Invoke($null,@($html,'v1.2.4','SHA256SUMS.txt',65536)) }
    }
    $asset=[GemLatch.ReleaseUpdate+Asset]::new()
    $asset.size=2
    $asset.digest='sha256:'+('0'*64)
    $valid=$engine.GetMethod('Valid',[Reflection.BindingFlags]'NonPublic,Static')
    if ($valid.Invoke($null,[object[]]@($asset,[byte[]]@(1,2)))) { throw 'Bad digest accepted' }
    Stub "$root\gemlatch.exe" '1.2.3'
    Stub "$root\next.exe" '1.2.4'
    [void][IO.Directory]::CreateDirectory("$root\scripts\tray")
    $preserve='allowlist.toml','scripts\tray\config.json','ngrok-local.yml','.runtime\secret.key','.runtime\last-workspace.txt','scripts\tray\appearance.txt'
    foreach ($path in $preserve+@('start.bat','scripts\stop.ps1')) { [IO.File]::WriteAllText("$root\$path",'before') }
    $cfgPath="$root\scripts\tray\config.json"
    [IO.File]::WriteAllText($cfgPath,'{}')
    foreach ($bad in '../escape','scripts/start.ps1','scripts/tray/config.json','.runtime/secret.key','unknown.exe') {
        Reject { Apply-Zip (Make-Zip $bad) }
    }
    $bytes=Make-Zip ''
    $client=[GemLatch.ReleaseUpdate]::new()
    $client.Progress=[hashtable]::Synchronized(@{})
    if ($client.Inspect($root) -or $client.Progress.Current -ne 'v1.2.3') { throw 'Empty cache status' }
    $archive="$cache\gemlatch-v1.2.4-windows-x86_64.zip"
    [IO.File]::WriteAllBytes($archive,$bytes)
    if ($client.Inspect($root) -or !$client.Progress.Pending) { throw 'Old unverified zip handling' }
    $asset.size=$bytes.Length
    $asset.digest='sha256:'+(Get-FileHash $archive).Hash.ToLowerInvariant()
    $remember=$engine.GetMethod('Remember',[Reflection.BindingFlags]'NonPublic,Static')
    [void]$remember.Invoke($null,[object[]]@($cache.psobject.BaseObject,'v1.2.4',$asset))
    $again=[GemLatch.ReleaseUpdate]::new()
    if ($again.Inspect($root) -ne 'v1.2.4') { throw 'Missing restart cache hint' }
    [IO.File]::WriteAllBytes($archive,[byte[]]@(9,8,7))
    Reject { $again.Inspect($root) }
    [IO.File]::WriteAllBytes($archive,$bytes)
    [IO.File]::WriteAllText("$cache\ready.txt","../bad"+[Environment]::NewLine+$asset.digest)
    Reject { $again.Inspect($root) }
    [void]$remember.Invoke($null,[object[]]@($cache.psobject.BaseObject,'v1.2.4',$asset))
    foreach ($pair in @(@('Timeout','timeout'),@('ProxyNameResolutionFailure','proxy'),@('ConnectFailure','network'))) {
        $errorCase=[Net.WebException]::new('private detail',[Net.WebExceptionStatus]$pair[0])
        if ($engine::Failure($errorCase) -ne $pair[1]) { throw 'Incorrect network error category' }
    }
    if ($engine::Failure([IO.InvalidDataException]::new()) -ne 'validation') { throw 'Incorrect validation error category' }
    # Run the real tray job in a private directory. Its only installation
    # target is a generated stub. Failed network jobs use no network at all.
    $AppDir="$root\scripts\tray"
    $cfg=@{RepoRoot=$root;AutoCheckUpdates=$true}
    $view=@{Gateway='online';Tunnel='online'}
    $ast=[Management.Automation.Language.Parser]::ParseFile("$repo\scripts\tray\gemlatch-tray.ps1",[ref]$null,[ref]$null)
    $ast.FindAll({param($a) $a.Name -in 'Start-ScriptJob','Close-ScriptJob','Start-ReleaseJob','Update-ReleaseJob' -and $a -is [Management.Automation.Language.FunctionDefinitionAst]},$false) |
        ForEach-Object { . ([scriptblock]::Create($_.Extent.Text)) }
    function Publish-View {}
    function Show-Notice($Title) { $script:Notice=$Title }
    function Write-Log($Message) { $script:Summary=$Message }
    function Finish-Check {
        if (!$ReleaseJob.Handle.AsyncWaitHandle.WaitOne(10000)) { throw 'Job timeout' }
        Update-ReleaseJob
    }
    Copy-Item "$repo\scripts\update.ps1","$repo\scripts\ReleaseUpdate.cs" "$root\scripts"
    Start-ReleaseJob $false -Inspect
    Finish-Check
    if ($ReadyTag -ne 'v1.2.4' -or $view.InstalledTag -ne 'v1.2.3' -or $Notice) { throw 'Offline tray inspection' }
    Start-ReleaseJob $true
    if ($ReleaseJob -or !$Notice) { throw 'Live service guard failed' }
    $stub='param($InstallRoot,$Action,$ProgressState);$ProgressState.Latest="v1.2.4";$ProgressState.Percent=65;while(!$ProgressState.Resume){Start-Sleep -Milliseconds 20};$ProgressState.Failure="timeout";throw "private"'
    [IO.File]::WriteAllText("$root\scripts\update.ps1",$stub)
    $NextCheck=Get-Date
    Update-ReleaseJob
    for ($n=0;$n -lt 200 -and !$ReleaseJob.Status.Percent;$n++) { Start-Sleep -Milliseconds 20 }
    Update-ReleaseJob
    $progressSeen=$View.UpdateHint
    $ReleaseJob.Status.Resume=$true
    Finish-Check
    if ($progressSeen -ne '65%' -or $ReadyTag -ne 'v1.2.4' -or $Summary -ne 'update failed timeout') { throw 'Progress or cached version lost' }
    if ([math]::Round(($NextCheck-(Get-Date)).TotalMinutes) -ne 2) { throw 'Incorrect retry delay' }
    [IO.File]::WriteAllText("$root\scripts\update.ps1",$stub.Replace('while(!$ProgressState.Resume)','while($false)').Replace('timeout','validation'))
    Start-ReleaseJob $false
    Finish-Check
    if ($ReadyTag -or $Summary -ne 'update failed validation') { throw 'Invalid update must not stay ready' }
    $view.HotReady=$true
    $view.AutoHot=$true
    $autoTest='param($InstallRoot,$Action,$ExpectedTag,$ProgressState)
        if($Action -eq "HotInstall" -and $ExpectedTag -eq "v1.2.4"){$ProgressState.Failure="rollback";throw "rollback"}
        [pscustomobject]@{Tag="v1.2.4";Installed=$false}'
    [IO.File]::WriteAllText("$root\scripts\update.ps1",$autoTest)
    Start-ReleaseJob $false
    Finish-Check
    if (!$AutoHotPending) { throw 'Did not schedule a verified upgrade' }
    [IO.File]::WriteAllText("$root\scripts\update.ps1",$autoTest.Replace('rollback','busy'))
    $Notice=''
    Update-ReleaseJob
    Finish-Check
    if ($Notice -or $FailedHotTag -or $ReadyTag -ne 'v1.2.4' -or [math]::Round(($NextCheck-(Get-Date)).TotalMinutes) -ne 60) {
        throw 'A busy gateway should defer silently and keep the cached tag'
    }
    [IO.File]::WriteAllText("$root\scripts\update.ps1",$autoTest)
    Start-ReleaseJob $false
    Finish-Check
    Update-ReleaseJob
    if ($ReleaseJob.Action -ne 'HotInstall') { throw 'Wrong live install mode' }
    Finish-Check
    if ($FailedHotTag -ne 'v1.2.4' -or $NextCheck -lt (Get-Date).AddHours(11)) { throw 'Rollback backoff lost' }
    Start-ReleaseJob $false
    Finish-Check
    if ($AutoHotPending) { throw 'Failed version was retried automatically' }
    $view.AutoHot=$false
    Start-ReleaseJob $true -Automatic
    if ($ReleaseJob) { throw 'Hot update without opt-in' }
    $laptop='{"Custom":"fixture","HomeComputer":{"SshAlias":"demo"}}'
    [IO.File]::WriteAllText($cfgPath,$laptop)
    foreach ($case in @({$again.Inspect($root)},{Apply-Zip $bytes})) {
        try { & $case; throw 'Old tray would overwrite the laptop menu' }
        catch { if ($engine::Failure($_.Exception.GetBaseException()) -ne 'homemenu') { throw } }
    }
    if (Test-Path "$cache\pending") { throw 'Incompatible package started a transaction' }
    $bytes=Make-Zip '' -WithHome
    $lock=[IO.File]::Open("$root\scripts\stop.ps1",'Open','Read','None')
    try { Reject { Apply-Zip $bytes } } finally { $lock.Dispose() }
    if ([IO.File]::ReadAllText("$root\start.bat") -ne 'before' -or (Test-Path "$root\start-delegate.bat")) { throw 'Partial swap not rolled back' }
    [void][IO.Directory]::CreateDirectory("$cache\pending\old")
    [IO.File]::Move("$root\start.bat","$cache\pending\old\start.bat")
    [IO.File]::WriteAllText("$root\start.bat",'interrupted')
    & "$repo\scripts\update.ps1" -Action Repair -InstallRoot $root
    if ([IO.File]::ReadAllText("$root\start.bat") -ne 'before') { throw 'Interrupted transaction not recovered' }
    Apply-Zip $bytes
    if ($again.Inspect($root)) { throw 'Old receipt advertised after install' }
    if ([IO.File]::ReadAllText("$root\start.bat") -ne 'after') { throw 'Upgrade incomplete' }
    foreach ($path in $preserve) {
        $expected=if ("$root\$path" -eq $cfgPath) { $laptop } else { 'before' }
        if ([IO.File]::ReadAllText("$root\$path") -cne $expected) { throw 'Local configuration changed' }
    }
    foreach ($file in 'gemlatch-tray.ps1','TrayMenu.cs','probe.ps1') {
        if ((Get-FileHash "$root\scripts\tray\$file").Hash -ne (Get-FileHash "$repo\scripts\tray\$file").Hash) { throw 'Home tray upgrade incomplete' }
    }
    Reject { Apply-Zip $bytes }
    [IO.File]::Delete("$root\gemlatch.exe")
    Stub "$root\gemlatch.exe" '1.2.5'
    Reject { Apply-Zip $bytes }
    if ($engine::BinaryVersion("$root\gemlatch.exe") -ne [version]'1.2.5') { throw 'Downgrade' }
    Write-Output 'Updater origin, tag, hash, extraction, locked-file rollback, interruption recovery, preservation and downgrade tests passed'
} finally {
    if ((Split-Path -Parent $root) -eq "$repo\.runtime" -and (Split-Path -Leaf $root) -match '^updater-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
