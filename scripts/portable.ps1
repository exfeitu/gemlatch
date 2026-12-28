# Shared by the Windows launcher and the tray. Never derive access from the shell's current directory.
function Get-GatewayBinary([string]$Directory) {
    $portable = Join-Path $Directory 'gemlatch.exe'
    if (Test-Path -LiteralPath $portable -PathType Leaf) { return $portable }
    $source = Join-Path $Directory 'target\release\gemlatch.exe'
    if (Test-Path -LiteralPath $source -PathType Leaf) { return $source }
    return $portable
}

function Resolve-GatewayWorkspace([string]$Directory, [string]$Requested, [switch]$IgnoreTray) {
    $binary = Get-GatewayBinary $Directory
    $homeDir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($binary))
    $chosen = $Requested
    if ([string]::IsNullOrWhiteSpace($chosen)) { $chosen = $env:GEMINI_MCP_WORKSPACE }
    $config = Join-Path $Directory 'scripts\tray\config.json'
    if (!$IgnoreTray -and [string]::IsNullOrWhiteSpace($chosen) -and (Test-Path -LiteralPath $config -PathType Leaf)) {
        $custom = [IO.File]::ReadAllText($config) | ConvertFrom-Json -ErrorAction Stop
        if (!$custom -or $custom -isnot [pscustomobject]) { throw 'Invalid saved configuration.' }
        if ($custom.PSObject.Properties['Workspace']) {
            $chosen = [string]$custom.Workspace
            if ([string]::IsNullOrWhiteSpace($chosen)) { throw 'Empty saved workspace. Select a workspace.' }
        }
    }
    $last = Join-Path $Directory '.runtime\last-workspace.txt'
    if ([string]::IsNullOrWhiteSpace($chosen) -and (Test-Path -LiteralPath $last -PathType Leaf)) {
        $chosen = [IO.File]::ReadAllText($last).Trim()
        if (!$chosen) { throw 'Empty last workspace. Select a workspace.' }
    }
    if ([string]::IsNullOrWhiteSpace($chosen)) { $chosen = $homeDir }
    if (!$Requested -and $chosen -notmatch '^(?:[A-Za-z]:[\\/]|\\\\)') { throw 'Saved workspace must be absolute.' }
    if (!(Test-Path -LiteralPath $chosen -PathType Container)) { throw 'Workspace is unavailable. Check the selected folder.' }
    $resolved = (Resolve-Path -LiteralPath $chosen -ErrorAction Stop).ProviderPath
    if ($resolved.TrimEnd('\') -ieq $homeDir.TrimEnd('\')) {
        $blocked = 'Extract GemLatch into a dedicated writable folder first.'
        if ($homeDir -eq [IO.Path]::GetPathRoot($homeDir) -or $homeDir -match '(?i)(^|\\)(_MEI[^\\]*|Rar\$[^\\]*|[^\\]*\.zip|\.(gemlatch-update|ssh|gnupg|aws|codex|git|kube))(\\|$)') { throw $blocked }
        foreach ($dir in @($env:TEMP,$env:TMP,$env:SystemRoot,$env:ProgramFiles,[Environment]::GetEnvironmentVariable('ProgramFiles(x86)'),$env:ProgramData)) {
            if ($dir -and ($homeDir+'\').StartsWith($dir.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) { throw $blocked }
        }
        foreach ($dir in @($env:USERPROFILE,$env:APPDATA,$env:LOCALAPPDATA)) {
            if ($dir -and ($dir+'\').StartsWith($homeDir.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)) { throw $blocked }
        }
        foreach ($dir in @([Environment]::GetFolderPath('DesktopDirectory'),[Environment]::GetFolderPath('MyDocuments'),"$env:USERPROFILE\Downloads")) {
            if ($homeDir -ieq $dir) { throw $blocked }
        }
        for ($item = [IO.DirectoryInfo]::new($homeDir); $item; $item = $item.Parent) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw $blocked }
        }
        $probe = Join-Path $homeDir ('.gemlatch-check-'+[guid]::NewGuid().ToString('N'))
        try {
            $stream=[IO.FileStream]::new($probe,'CreateNew','Write','None',1,'DeleteOnClose')
            $stream.Dispose()
        } catch { throw $blocked }
    }
    return $resolved
}
