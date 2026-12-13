#requires -Version 5.1
# 渲染 GemLatch 托盘图标：四种状态的多尺寸 .ico + 明暗双主题预览图 + 16px 逐像素检查图
# 用法：powershell -ExecutionPolicy Bypass -File scripts\tray\render-icons.ps1
#       （托盘首次启动发现缺 ico 时会自动调用一次；改配色后重跑即可，退出重开托盘生效）
param([string]$OutDir = $PSScriptRoot)

Add-Type -AssemblyName System.Drawing
$ErrorActionPreference = 'Stop'

# 字标：GemLatch 的 G
$Glyph = 'G'

$States = @(
    [pscustomobject]@{ Name = 'online';  C1 = '#5EEA9B'; C2 = '#047857'; Glyph = '#FFFFFF' },
    [pscustomobject]@{ Name = 'local';   C1 = '#FCC94F'; C2 = '#B45309'; Glyph = '#FFFFFF' },
    [pscustomobject]@{ Name = 'alert';   C1 = '#FCA5A5'; C2 = '#B91C1C'; Glyph = '#FFFFFF' },
    [pscustomobject]@{ Name = 'offline'; C1 = '#9AA7B8'; C2 = '#404C5E'; Glyph = '#F1F5F9' }
)

$IcoSizes   = @(16, 20, 24, 32, 40, 48, 64, 128, 256)
$SheetSizes = @(16, 20, 24, 32, 48, 64)

# 按尺寸自适应：小尺寸字标给足"墨"且不描内边；大尺寸收敛留白。
# 注意 G 是大写字形（cap height），同字号下比小写 n 大得多，所以系数比 n 版小。
function Get-SizeProfile {
    param([int]$Size)
    if ($Size -le 16) { return [pscustomobject]@{ Glyph = 0.72; Radius = 0.235; Stroke = 0.00; Nudge = -0.010 } }
    if ($Size -le 20) { return [pscustomobject]@{ Glyph = 0.70; Radius = 0.230; Stroke = 0.00; Nudge = -0.012 } }
    if ($Size -le 24) { return [pscustomobject]@{ Glyph = 0.68; Radius = 0.220; Stroke = 0.00; Nudge = -0.018 } }
    if ($Size -le 32) { return [pscustomobject]@{ Glyph = 0.66; Radius = 0.215; Stroke = 0.040; Nudge = -0.022 } }
    if ($Size -le 64) { return [pscustomobject]@{ Glyph = 0.64; Radius = 0.205; Stroke = 0.040; Nudge = -0.026 } }
    return [pscustomobject]@{ Glyph = 0.60; Radius = 0.200; Stroke = 0.035; Nudge = -0.030 }
}

function New-RoundedPath {
    param([single]$Size, [single]$Radius)
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $d = $Radius * 2
    $path.AddArc([single]0, [single]0, $d, $d, 180, 90)
    $path.AddArc([single]($Size - $d), [single]0, $d, $d, 270, 90)
    $path.AddArc([single]($Size - $d), [single]($Size - $d), $d, $d, 0, 90)
    $path.AddArc([single]0, [single]($Size - $d), $d, $d, 90, 90)
    $path.CloseFigure()
    return $path
}

function New-BadgeBitmap {
    param(
        [int]$Size, [string]$C1, [string]$C2, [string]$GlyphColor,
        [single]$RadiusRatio = 0.21,
        [single]$GlyphScale  = 0.66,
        [single]$Nudge       = -0.02,
        [single]$StrokeRatio = 0.04
    )

    $bmp = [System.Drawing.Bitmap]::new($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $bmp.SetResolution(96, 96)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAlias
    $g.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)

    $radius = [single][Math]::Max(2.0, $Size * $RadiusRatio)
    $path   = New-RoundedPath -Size ([single]$Size) -Radius $radius
    $rect   = [System.Drawing.Rectangle]::new(0, 0, $Size, $Size)

    $grad = [System.Drawing.Drawing2D.LinearGradientBrush]::new($rect,
        [System.Drawing.ColorTranslator]::FromHtml($C1),
        [System.Drawing.ColorTranslator]::FromHtml($C2), [single]115)
    $g.FillPath($grad, $path)

    if ($StrokeRatio -gt 0) {
        $penW = [single][Math]::Max(1.0, $Size * $StrokeRatio)
        $pen  = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(56, 255, 255, 255), $penW)
        $g.DrawPath($pen, $path)
        $pen.Dispose()
    }

    $font = [System.Drawing.Font]::new('Segoe UI', [single]($Size * $GlyphScale), [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $sf = [System.Drawing.StringFormat]::new()
    $sf.Alignment     = [System.Drawing.StringAlignment]::Center
    $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
    $txtBrush = [System.Drawing.SolidBrush]::new([System.Drawing.ColorTranslator]::FromHtml($GlyphColor))
    $textRect = [System.Drawing.RectangleF]::new([single]0, [single]($Size * $Nudge), [single]$Size, [single]$Size)
    $g.DrawString($Glyph, $font, $txtBrush, $textRect, $sf)

    $g.Dispose()
    $grad.Dispose(); $txtBrush.Dispose(); $font.Dispose(); $sf.Dispose(); $path.Dispose()
    return $bmp
}

function New-StateBitmap {
    param([int]$Size, [string]$C1, [string]$C2, [string]$GlyphColor)
    $pr = Get-SizeProfile -Size $Size

    # 小尺寸走 4x 超采样再缩回来：比直接在 16px 上抗锯齿更干净，字形不会糊成一团
    if ($Size -le 24) {
        $big = New-BadgeBitmap -Size ($Size * 4) -C1 $C1 -C2 $C2 -GlyphColor $GlyphColor `
            -RadiusRatio $pr.Radius -GlyphScale $pr.Glyph -Nudge $pr.Nudge -StrokeRatio $pr.Stroke
        $small = [System.Drawing.Bitmap]::new($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $small.SetResolution(96, 96)
        $gs = [System.Drawing.Graphics]::FromImage($small)
        $gs.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $gs.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $gs.Clear([System.Drawing.Color]::Transparent)
        $gs.DrawImage($big, [System.Drawing.Rectangle]::new(0, 0, $Size, $Size))
        $gs.Dispose()
        $big.Dispose()
        return $small
    }

    return New-BadgeBitmap -Size $Size -C1 $C1 -C2 $C2 -GlyphColor $GlyphColor `
        -RadiusRatio $pr.Radius -GlyphScale $pr.Glyph -Nudge $pr.Nudge -StrokeRatio $pr.Stroke
}

function Write-Ico {
    param([string]$Path, [string]$C1, [string]$C2, [string]$GlyphColor, [int[]]$Sizes)

    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($s in $Sizes) {
        $bmp = New-StateBitmap -Size $s -C1 $C1 -C2 $C2 -GlyphColor $GlyphColor
        $ms  = [System.IO.MemoryStream]::new()
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $entries.Add([pscustomobject]@{ Size = $s; Data = $ms.ToArray() })
        $bmp.Dispose(); $ms.Dispose()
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
    param([string]$Path, [string]$Bg, [string]$Fg)

    $pad    = 26
    $gap    = 20
    $iconH  = 128
    $rowH   = $iconH + 48
    $labelW = 96
    $width  = $pad * 2 + $labelW + ($SheetSizes | Measure-Object -Sum).Sum + $gap * ($SheetSizes.Count - 1)
    $height = $pad * 2 + $rowH * $States.Count

    $bmp = [System.Drawing.Bitmap]::new([int]$width, [int]$height)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $g.Clear([System.Drawing.ColorTranslator]::FromHtml($Bg))

    $fName = [System.Drawing.Font]::new('Consolas', [single]14, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $fNum  = [System.Drawing.Font]::new('Segoe UI', [single]10, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
    $br    = [System.Drawing.SolidBrush]::new([System.Drawing.ColorTranslator]::FromHtml($Fg))

    $y = $pad
    foreach ($st in $States) {
        $g.DrawString($st.Name, $fName, $br, [single]$pad, [single]($y + $iconH / 2 - 8))
        $x = $pad + $labelW
        foreach ($s in $SheetSizes) {
            $icon = New-StateBitmap -Size $s -C1 $st.C1 -C2 $st.C2 -GlyphColor $st.Glyph
            $iy = [int]($y + ($iconH - $s) / 2)
            $g.DrawImage($icon, [int]$x, $iy, $s, $s)
            $g.DrawString([string]$s, $fNum, $br, [single]$x, [single]($y + $iconH + 12))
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
    param([string]$Path, [int]$Size = 16, [int]$Zoom = 10)

    $pad = 24
    $gap = 24
    $cell = $Size * $Zoom
    $bmp = [System.Drawing.Bitmap]::new([int]($pad * 2 + ($cell + $gap) * $States.Count), [int]($pad * 2 + $cell))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
    $g.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
    $g.Clear([System.Drawing.ColorTranslator]::FromHtml('#EEF2F7'))

    $fNum = [System.Drawing.Font]::new('Consolas', [single]12, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $br   = [System.Drawing.SolidBrush]::new([System.Drawing.ColorTranslator]::FromHtml('#334155'))

    $x = $pad
    foreach ($st in $States) {
        $icon = New-StateBitmap -Size $Size -C1 $st.C1 -C2 $st.C2 -GlyphColor $st.Glyph
        $g.DrawImage($icon, [int]$x, [int]$pad, $cell, $cell)
        $g.DrawString(("{0} @{1}px" -f $st.Name, $Size), $fNum, $br, [single]$x, [single]($pad + $cell + 6))
        $icon.Dispose()
        $x += $cell + $gap
    }
    $g.Dispose()
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}

if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }

foreach ($st in $States) {
    Write-Ico -Path (Join-Path $OutDir ("gemlatch-{0}.ico" -f $st.Name)) -C1 $st.C1 -C2 $st.C2 -GlyphColor $st.Glyph -Sizes $IcoSizes
}

New-PreviewSheet -Path (Join-Path $OutDir 'preview-light.png') -Bg '#EEF2F7' -Fg '#334155'
New-PreviewSheet -Path (Join-Path $OutDir 'preview-dark.png')  -Bg '#0B1220' -Fg '#CBD5E1'
New-ZoomSheet -Path (Join-Path $OutDir 'preview-zoom16.png') -Size 16 -Zoom 12
New-ZoomSheet -Path (Join-Path $OutDir 'preview-zoom20.png') -Size 20 -Zoom 10

Get-ChildItem $OutDir -Filter '*.ico' | ForEach-Object { "{0}  {1} bytes" -f $_.Name, $_.Length }
Get-ChildItem $OutDir -Filter 'preview-*.png' | ForEach-Object { "{0}  {1} bytes" -f $_.Name, $_.Length }
