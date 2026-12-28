#requires -Version 5.1
# Build tray, application and Windows notification artwork from one SVG.
param(
    [string]$OutDir,
    [switch]$AssetsOnly,
    [ValidateSet('system','light','dark')][string]$Theme = 'system'
)

$ErrorActionPreference = 'Stop'
if (!$OutDir) { $OutDir = $PSScriptRoot }
$OutDir = [IO.Path]::GetFullPath($OutDir)
Add-Type -AssemblyName System.Drawing, PresentationCore, WindowsBase

if ($Theme -eq 'system') {
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    $light = Get-ItemPropertyValue $key SystemUsesLightTheme -ErrorAction SilentlyContinue
    $Theme = if ($light -eq 0) { 'dark' } else { 'light' }
}

$source = Join-Path $PSScriptRoot 'gemlatch.svg'
[xml]$svg = [IO.File]::ReadAllText($source)
$viewSize = [double]($svg.svg.viewBox.Split(' ')[2])
$GlStates = @('online', 'local', 'alert', 'offline')
$DcStates = @('on', 'starting', 'off')
$IcoSizes   = @(16, 20, 24, 32, 40, 48, 64, 128, 256)
$SheetSizes = @(16, 20, 24, 32, 48, 64)

# The full-color identity and the state variants always come from this SVG.
# Version the paths so both Windows and existing installations drop stale icons.
if ($AssetsOnly) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $fingerprint = foreach ($path in $source,$PSCommandPath) {
            [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($path))).Replace('-','').Substring(0,16)
        }
    } finally { $sha.Dispose() }
    $OutDir = Join-Path $OutDir ("icons-{0}-{1}" -f $Theme,($fingerprint -join ''))
}
$states = [ordered]@{}
foreach ($gl in $GlStates) {
    foreach ($dc in $DcStates) {
        $states["$gl-$dc"] = Join-Path $OutDir "gemlatch-$gl-$dc.ico"
    }
}
$assets = [pscustomobject]@{
    States = $states
    Application = $states['online-on']
    Logo = Join-Path $OutDir 'gemlatch.png'
    Theme = $Theme
}
function Get-AssetDigest {
    $hash = [Security.Cryptography.SHA256]::Create()
    try {
        $parts = foreach ($file in (@($states.Values) + @($assets.Logo))) {
            [BitConverter]::ToString($hash.ComputeHash([IO.File]::ReadAllBytes($file)))
        }
        return ($parts -join '|')
    } finally { $hash.Dispose() }
}
if ($AssetsOnly) {
    $stamp = Join-Path $OutDir 'icons.sha256'
    try {
        if ([IO.File]::Exists($stamp) -and [IO.File]::ReadAllText($stamp) -ceq (Get-AssetDigest)) {
            return $assets
        }
    } catch [IO.IOException] { } # A missing or interrupted cache is rebuilt below.
}

# The SVG path syntax is also supported by WPF. Keep both service layers
# independent, including amber transitions and the red gateway alert.
function New-IconLayer {
    param([string]$Id, [string]$Mode, [string]$State)
    $node = $svg.SelectSingleNode("//*[@id='$Id']")
    $gradient = $svg.SelectSingleNode("//*[@id='$Id-gradient']")
    $dim = if ($Mode -eq 'dark') { '75736E 75736E' } else { 'B5B1AC B5B1AC' }
    $colors = switch ($State) {
        'local'    { 'FBBF24 D97706' }
        'starting' { 'FBBF24 D97706' }
        'alert'    { 'F87171 DC2626' }
        'offline'  { $dim }
        'off'      { $dim }
        default    { $node.GetAttribute("data-$Mode") }
    }
    $from, $to = $colors.Split(' ')
    $brush = [Windows.Media.LinearGradientBrush]::new(
        [Windows.Media.ColorConverter]::ConvertFromString("#$from"),
        [Windows.Media.ColorConverter]::ConvertFromString("#$to"),
        [Windows.Point]::new(0,0),
        [Windows.Point]::new([double]$gradient.x2.TrimEnd('%')/100, [double]$gradient.y2.TrimEnd('%')/100)
    )
    return [Windows.Media.GeometryDrawing]::new($brush, $null, [Windows.Media.Geometry]::Parse($node.d))
}

$layers = @{}
foreach ($mode in 'light','dark') {
    foreach ($state in $GlStates) { $layers["$mode-$state"] = New-IconLayer ngrok $mode $state }
    foreach ($state in $DcStates) { $layers["$mode-$state"] = New-IconLayer mcp $mode $state }
}

# Supersample the SVG, then downscale with premultiplied alpha for tray sizes.
function New-StateBitmap {
    param([int]$Size, $Gl, $Dc, [string]$Mode = $Theme)
    $scale = if ($Size -le 24) { 12 } elseif ($Size -le 64) { 6 } else { 3 }
    $side = $Size * $scale
    $visual = [Windows.Media.DrawingVisual]::new()
    $context = $visual.RenderOpen()
    try {
        $context.PushTransform([Windows.Media.ScaleTransform]::new($side/$viewSize, $side/$viewSize))
        $context.DrawDrawing($layers["$Mode-$Dc"])
        $context.DrawDrawing($layers["$Mode-$Gl"])
        $context.Pop()
    } finally { $context.Close() }

    $raster = [Windows.Media.Imaging.RenderTargetBitmap]::new($side, $side, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $raster.Render($visual)
    $small = [Windows.Media.Imaging.TransformedBitmap]::new($raster, [Windows.Media.ScaleTransform]::new(1/$scale, 1/$scale))
    $bmp = [Drawing.Bitmap]::new($Size, $Size, [Drawing.Imaging.PixelFormat]::Format32bppPArgb)
    $rect = [Drawing.Rectangle]::new(0, 0, $Size, $Size)
    $bits = $bmp.LockBits($rect, [Drawing.Imaging.ImageLockMode]::WriteOnly, $bmp.PixelFormat)
    try {
        $small.CopyPixels([Windows.Int32Rect]::Empty, $bits.Scan0, $Size * $bits.Stride, $bits.Stride)
    } finally { $bmp.UnlockBits($bits) }
    return $bmp
}

function Write-Ico {
    param([string]$Path, $Gl, $Dc, [int[]]$Sizes)

    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($s in $Sizes) {
        $bmp = New-StateBitmap -Size $s -Gl $Gl -Dc $Dc
        $ms  = [System.IO.MemoryStream]::new()
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $entries.Add([pscustomobject]@{ Size = $s; Data = $ms.ToArray() })
        $bmp.Dispose(); $ms.Dispose()
    }

    # The notification PNG is byte-for-byte the 128 px application icon frame.
    if ($Path -eq $assets.Application) {
        $logo = $entries | Where-Object Size -EQ 128
        [IO.File]::WriteAllBytes($assets.Logo, $logo.Data)
    }
    $fs = [System.IO.File]::Create($Path)
    $bw = [System.IO.BinaryWriter]::new($fs)
    $bw.Write([UInt16]0); $bw.Write([UInt16]1); $bw.Write([UInt16]$entries.Count)
    $offset = 6 + 16 * $entries.Count
    foreach ($e in $entries) {
        $dim = 0
        if ($e.Size -lt 256) { $dim = $e.Size }
        $bw.Write([byte]$dim); $bw.Write([byte]$dim)
        $bw.Write([byte]0);    $bw.Write([byte]0)
        $bw.Write([UInt16]1);  $bw.Write([UInt16]32)
        $bw.Write([UInt32]$e.Data.Length)
        $bw.Write([UInt32]$offset)
        $offset += $e.Data.Length
    }
    foreach ($e in $entries) { $bw.Write($e.Data) }
    $bw.Flush(); $bw.Dispose(); $fs.Dispose()
}

function New-PreviewSheet {
    param([string]$Path, [string]$Bg, [string]$Fg, $Pairs, [string]$Mode)

    $pad    = 26
    $gap    = 20
    $iconH  = 80
    $rowH   = $iconH + 34
    $labelW = 148
    $width  = $pad * 2 + $labelW + ($SheetSizes | Measure-Object -Sum).Sum + $gap * ($SheetSizes.Count - 1)
    $height = $pad * 2 + $rowH * $Pairs.Count

    $bmp = [System.Drawing.Bitmap]::new([int]$width, [int]$height)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $g.Clear([System.Drawing.ColorTranslator]::FromHtml($Bg))

    $fName = [System.Drawing.Font]::new('Consolas', [single]13, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $fNum  = [System.Drawing.Font]::new('Segoe UI', [single]10, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
    $br    = [System.Drawing.SolidBrush]::new([System.Drawing.ColorTranslator]::FromHtml($Fg))

    $y = $pad
    foreach ($pair in $Pairs) {
        $g.DrawString($pair.Label, $fName, $br, [single]$pad, [single]($y + $iconH / 2 - 7))
        $x = $pad + $labelW
        foreach ($s in $SheetSizes) {
            $icon = New-StateBitmap -Size $s -Gl $pair.Gl -Dc $pair.Dc -Mode $Mode
            $iy = [int]($y + ($iconH - $s) / 2)
            $g.DrawImage($icon, [int]$x, $iy, $s, $s)
            $g.DrawString([string]$s, $fNum, $br, [single]$x, [single]($y + $iconH + 6))
            $icon.Dispose()
            $x += $s + $gap
        }
        $y += $rowH
    }

    $g.Dispose()
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}

function New-ZoomSheet {
    param([string]$Path, [int]$Size = 16, [int]$Zoom = 12, $Pairs)

    $pad = 24
    $gap = 24
    $cell = $Size * $Zoom
    $bmp = [System.Drawing.Bitmap]::new([int]($pad * 2 + ($cell + $gap) * $Pairs.Count - $gap), [int]($pad * 2 + $cell + 22))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
    $g.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
    $g.Clear([System.Drawing.ColorTranslator]::FromHtml('#EEF2F7'))

    $fNum = [System.Drawing.Font]::new('Consolas', [single]12, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $br   = [System.Drawing.SolidBrush]::new([System.Drawing.ColorTranslator]::FromHtml('#334155'))

    $x = $pad
    foreach ($pair in $Pairs) {
        $icon = New-StateBitmap -Size $Size -Gl $pair.Gl -Dc $pair.Dc
        $g.DrawImage($icon, [int]$x, [int]$pad, $cell, $cell)
        $g.DrawString(("{0} @{1}px" -f $pair.Label, $Size), $fNum, $br, [single]$x, [single]($pad + $cell + 6))
        $icon.Dispose()
        $x += $cell + $gap
    }
    $g.Dispose()
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}

[void][IO.Directory]::CreateDirectory($OutDir)
foreach ($gl in $GlStates) {
    foreach ($dc in $DcStates) {
        Write-Ico -Path $states["$gl-$dc"] -Gl $gl -Dc $dc -Sizes $IcoSizes
    }
}
if ($AssetsOnly) {
    [IO.File]::WriteAllText($stamp,(Get-AssetDigest))
    return $assets
}

# 典型组合预览
$previewPairs = @(
    [pscustomobject]@{ Label = 'online + dc:on';   Gl = $GlStates[0]; Dc = $DcStates[0] },
    [pscustomobject]@{ Label = 'online + dc:off';  Gl = $GlStates[0]; Dc = $DcStates[2] },
    [pscustomobject]@{ Label = 'local  + dc:on';   Gl = $GlStates[1]; Dc = $DcStates[0] },
    [pscustomobject]@{ Label = 'alert  + dc:on';   Gl = $GlStates[2]; Dc = $DcStates[0] },
    [pscustomobject]@{ Label = 'offline + dc:on';  Gl = $GlStates[3]; Dc = $DcStates[0] },
    [pscustomobject]@{ Label = 'offline + dc:off'; Gl = $GlStates[3]; Dc = $DcStates[2] }
)

New-PreviewSheet -Path (Join-Path $OutDir 'preview-light.png') -Bg '#EEF2F7' -Fg '#334155' -Mode light -Pairs $previewPairs
New-PreviewSheet -Path (Join-Path $OutDir 'preview-dark.png')  -Bg '#0B1220' -Fg '#CBD5E1' -Mode dark -Pairs $previewPairs
New-ZoomSheet -Path (Join-Path $OutDir 'preview-zoom16.png') -Size 16 -Zoom 12 -Pairs $previewPairs[0,1,4,5]
New-ZoomSheet -Path (Join-Path $OutDir 'preview-zoom20.png') -Size 20 -Zoom 10 -Pairs $previewPairs[0,1,4,5]

Get-ChildItem $OutDir -Filter 'gemlatch-*-*.ico' | ForEach-Object { "{0}  {1} bytes" -f $_.Name, $_.Length }
Get-ChildItem $OutDir -Filter 'preview-*.png' | ForEach-Object { "{0}  {1} bytes" -f $_.Name, $_.Length }
