#requires -Version 5.1
# Opt in to real GitHub traffic. The original binary is only copied.
param([Parameter(Mandatory)][string]$OlderExe,[switch]$Direct)
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
$path=Join-Path $repo ('.runtime\test-network-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($path)
Copy-Item -LiteralPath $OlderExe -Destination (Join-Path $path 'gemlatch.exe')
[IO.File]::WriteAllText((Join-Path $path 'allowlist.toml'),'preserve')
$code=[IO.File]::ReadAllText((Join-Path $repo 'scripts\ReleaseUpdate.cs'))
if ($Direct) {
    # Process-local no-proxy environment. No registry or machine setting changes.
    $code=$code.Replace('this(WebRequest.GetSystemWebProxy())','this(new WebProxy())')
}
Add-Type -TypeDefinition $code -ReferencedAssemblies System.Core,System.IO.Compression,System.Web.Extensions
$client=[GemLatch.ReleaseUpdate]::new()
try {
    $tag=$client.Run($path,$false,'')
    if (!$tag) { throw 'Expected an upgrade.' }
    $client.Routes | ForEach-Object { Write-Output $_ }
    if ($Direct -and ($client.Routes -match ' proxy$')) { throw 'Unexpected proxy.' }
    if ($client.Routes.Count -lt 5) { throw 'Missing redirect evidence.' }
    $zip=Get-ChildItem -LiteralPath "$path\.runtime\updates" -Filter '*.zip'
    Write-Output ("Verified {0} SHA256 {1}" -f $tag,(Get-FileHash -LiteralPath $zip.FullName).Hash)
    $result=& (Join-Path $repo 'scripts\update.ps1') -Action Install -InstallRoot $path -ExpectedTag $tag
    if (!$result.Installed -or [IO.File]::ReadAllText("$path\allowlist.toml") -ne 'preserve') { throw 'Install failed.' }
    if ($client.Run($path,$false,'')) { throw 'Repeated update.' }
    Write-Output "Installed in isolated copy. No repeat update."
} catch {
    $client.Routes | ForEach-Object { Write-Output $_ }
    $cause=$_.Exception.GetBaseException()
    throw ("Validation failed: {0} {1}" -f $cause.GetType().Name,$cause.Status)
}
