#requires -Version 5.1
[CmdletBinding()]
param([string]$OutDir)
if (-not $OutDir) { $OutDir = Join-Path $PSScriptRoot '..\..\.runtime\tray-review' }

$ErrorActionPreference = 'Stop'
$dir = (New-Item -ItemType Directory -Path $OutDir -Force).FullName
$icon = Join-Path $PSScriptRoot 'gemlatch-online-off.ico'
if (-not (Test-Path -LiteralPath $icon)) {
    $icons = Join-Path $dir 'icons'
    & (Join-Path $PSScriptRoot 'render-icons.ps1') -OutDir $icons | Out-Null
    $icon = Join-Path $icons 'gemlatch-online-off.ico'
}
$resources = Get-ChildItem -LiteralPath (Split-Path -Parent $icon) -Filter 'gemlatch-*-*.ico' | ForEach-Object { "/resource:$($_.FullName),$($_.Name)" }
$exe = Join-Path $dir 'GemLatch-Preview.exe'
$compiler = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $compiler /nologo /target:winexe /optimize+ "/out:$exe" "/win32icon:$icon" @resources (Join-Path $PSScriptRoot 'TrayMenu.cs') (Join-Path $PSScriptRoot 'Preview.cs')
if ($LASTEXITCODE) { throw 'Preview build failed' }
$p = Start-Process -WindowStyle Hidden -FilePath $exe -ArgumentList '--capture',('"'+$dir+'"') -Wait -PassThru
if ($p.ExitCode) { throw "Capture failed ($($p.ExitCode))" }
$exe
