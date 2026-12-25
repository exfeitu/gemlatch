#requires -Version 5.1
# 渲染 GemLatch + Desktop Commander 双状态托盘图标：
#   左半：GemLatch（四芒星 ◆）  — online 绿 / local 琥珀 / alert 红 / offline 灰
#   右半：Desktop Commander（终端 >）— on 亮蓝 / starting 琥珀 / off 深灰
# 用法：powershell -ExecutionPolicy Bypass -File scripts\tray\render-icons.ps1
param([string]$OutDir = $PSScriptRoot)

Add-Type -AssemblyName System.Drawing
$ErrorActionPreference = 'Stop'

$GlStates = @(
    [pscustomobject]@{ Name = 'online';  C1 = '#34D399'; C2 = '#059669'; Glyph = '#FFFFFF'; Alpha = 255 },
    [pscustomobject]@{ Name = 'local';   C1 = '#FBBF24'; C2 = '#D97706'; Glyph = '#FFFFFF'; Alpha = 255 },
    [pscustomobject]@{ Name = 'alert';   C1 = '#F87171'; C2 = '#DC2626'; Glyph = '#FFFFFF'; Alpha = 255 },
    [pscustomobject]@{ Name = 'offline'; C1 = '#64748B'; C2 = '#334155'; Glyph = '#E2E8F0'; Alpha = 175 }
)

$DcStates = @(
    [pscustomobject]@{ Name = 'on';       C1 = '#38BDF8'; C2 = '#0284C7'; Glyph = '#FFFFFF'; Alpha = 255 },
    [pscustomobject]@{ Name = 'starting'; C1 = '#FBBF24'; C2 = '#D97706'; Glyph = '#FFFFFF'; Alpha = 255 },
    [pscustomobject]@{ Name = 'off';      C1 = '#475569'; C2 = '#1E293B'; Glyph = '#CBD5E1'; Alpha = 155 }
)

$IcoSizes   = @(16, 20, 24, 32, 40, 48, 64, 128, 256)
$SheetSizes = @(16, 20, 24, 32, 48, 64)

function Get-SizeProfile {
    param([int]$Size)
    if ($Size -le 16) { return [pscustomobject]@{ Radius = 0.24; Stroke = 0.00; Seam = 0.045; StarR = 0.195; ChevW = 0.145; ChevH = 0.165; ChevPen = 0.088 } }
    if ($Size -le 20) { return [pscustomobject]@{ Radius = 0.235; Stroke = 0.00; Seam = 0.040; StarR = 0.190; ChevW = 0.145; ChevH = 0.165; ChevPen = 0.082 } }
    if ($Size -le 24) { return [pscustomobject]@{ Radius = 0.23; Stroke = 0.00; Seam = 0.036; StarR = 0.185; ChevW = 0.140; ChevH = 0.165; ChevPen = 0.078 } }
    if ($Size -le 32) { return [pscustomobject]@{ Radius = 0.22; Stroke = 0.032; Seam = 0.030; StarR = 0.180; ChevW = 0.135; ChevH = 0.165; ChevPen = 0.074 } }
    return [pscustomobject]@{ Radius = 0.21; Stroke = 0.028; Seam = 0.024; StarR = 0.175; ChevW = 0.130; ChevH = 0.165; ChevPen = 0.068 }
}

function New-RoundedPath {
    param([single]$X, [single]$Y, [single]$W, [single]$H, [single]$Radius)
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $d = $Radius * 2
    $path.AddArc($X, $Y, $d, $d, 180, 90)
    $path.AddArc([single]($X + $W - $d), $Y, $d, $d, 270, 90)
    $path.AddArc([single]($X + $W - $d), [single]($Y + $H - $d), $d, $d, 0, 90)
    $path.AddArc($X, [single]($Y + $H - $d), $d, $d, 90, 90)
    $path.CloseFigure()
    return $path
}

function New-SparklePath {
    param([single]$Cx, [single]$Cy, [single]$R)
    # 经典四芒星（Gemini Sparkle）：外尖角 R，内凹控制点 0.22*R
    $k = [single]($R * 0.22)
    $p = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $top    = [System.Drawing.PointF]::new($Cx, [single]($Cy - $R))
    $right  = [System.Drawing.PointF]::new([single]($Cx + $R), $Cy)
    $bottom = [System.Drawing.PointF]::new($Cx, [single]($Cy + $R))
    $left   = [System.Drawing.PointF]::new([single]($Cx - $R), $Cy)

    $p.AddBezier($top,    [System.Drawing.PointF]::new([single]($Cx + $k), [single]($Cy - $k)), [System.Drawing.PointF]::new([single]($Cx + $k), [single]($Cy - $k)), $right)
    $p.AddBezier($right,  [System.Drawing.PointF]::new([single]($Cx + $k), [single]($Cy + $k)), [System.Drawing.PointF]::new([single]($Cx + $k), [single]($Cy + $k)), $bottom)
    $p.AddBezier($bottom, [System.Drawing.PointF]::new([single]($Cx - $k), [single]($Cy + $k)), [System.Drawing.PointF]::new([single]($Cx - $k), [single]($Cy + $k)), $left)
    $p.AddBezier($left,   [System.Drawing.PointF]::new([single]($Cx - $k), [single]($Cy - $k)), [System.Drawing.PointF]::new([single]($Cx - $k), [single]($Cy - $k)), $top)
    $p.CloseFigure()
    return $p
}

function New-DualBadgeBitmap {
    param(
        [int]$Size,
        $Gl,
        $Dc,
        $Profile
    )

    $bmp = [System.Drawing.Bitmap]::new($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $bmp.SetResolution(96, 96)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode   = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)

    $s = [single]$Size
    $half = [single]($s / 2.0)
    $radius = [single][Math]::Max(2.0, $s * $Profile.Radius)
    $clipPath = New-RoundedPath -X 0 -Y 0 -W $s -H $s -Radius $radius

    $g.SetClip($clipPath)

    # 左半：GemLatch 渐变
    $leftRect = [System.Drawing.RectangleF]::new(0, 0, [single]($half + 1.0), $s)
    $glGrad = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
        $leftRect,
        [System.Drawing.ColorTranslator]::FromHtml($Gl.C1),
        [System.Drawing.ColorTranslator]::FromHtml($Gl.C2),
        [single]115
    )
    $g.FillRectangle($glGrad, $leftRect)
    $glGrad.Dispose()

    # 右半：Desktop Commander 渐变
    $rightRect = [System.Drawing.RectangleF]::new($half, 0, [single]($s - $half + 1.0), $s)
    $dcGrad = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
        $rightRect,
        [System.Drawing.ColorTranslator]::FromHtml($Dc.C1),
        [System.Drawing.ColorTranslator]::FromHtml($Dc.C2),
        [single]115
    )
    $g.FillRectangle($dcGrad, $rightRect)
    $dcGrad.Dispose()

    # 顶部微高光（让大尺寸更有质感）
    if ($Size -ge 32) {
        $glossRect = [System.Drawing.RectangleF]::new(0, 0, $s, [single]($s * 0.45))
        $gloss = [System.Drawing.Drawing2D.LinearGradientBrush]::new(
            $glossRect,
            [System.Drawing.Color]::FromArgb(34, 255, 255, 255),
            [System.Drawing.Color]::FromArgb(0, 255, 255, 255),
            [single]90
        )
        $g.FillRectangle($gloss, $glossRect)
        $gloss.Dispose()
    }

    # 中央分割线
    $seamW = [single][Math]::Max(1.0, $s * $Profile.Seam)
    $seamBrush = [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb(130, 15, 23, 42))
    $g.FillRectangle($seamBrush, [single]($half - $seamW / 2.0), [single]0, $seamW, $s)
    $seamBrush.Dispose()

    # 左半图标：GemLatch 四芒星 ◆
    $glBase = [System.Drawing.ColorTranslator]::FromHtml($Gl.Glyph)
    $glColor = [System.Drawing.Color]::FromArgb($Gl.Alpha, $glBase.R, $glBase.G, $glBase.B)
    $glBrush = [System.Drawing.SolidBrush]::new($glColor)
    $starPath = New-SparklePath -Cx ([single]($s * 0.255)) -Cy ([single]($s * 0.50)) -R ([single]($s * $Profile.StarR))
    $g.FillPath($glBrush, $starPath)
    $starPath.Dispose()
    $glBrush.Dispose()

    # 右半图标：Desktop Commander 终端尖括号 >
    $dcBase = [System.Drawing.ColorTranslator]::FromHtml($Dc.Glyph)
    $dcColor = [System.Drawing.Color]::FromArgb($Dc.Alpha, $dcBase.R, $dcBase.G, $dcBase.B)
    $penW = [single][Math]::Max(1.2, $s * $Profile.ChevPen)
    $dcPen = [System.Drawing.Pen]::new($dcColor, $penW)
    $dcPen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $dcPen.EndCap   = [System.Drawing.Drawing2D.LineCap]::Round
    $dcPen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round

    $cx = [single]($s * 0.745)
    $cy = [single]($s * 0.50)
    $cw = [single]($s * $Profile.ChevW)
    $ch = [single]($s * $Profile.ChevH)
    $pts = [System.Drawing.PointF[]]@(
        [System.Drawing.PointF]::new([single]($cx - $cw * 0.52), [single]($cy - $ch)),
        [System.Drawing.PointF]::new([single]($cx + $cw * 0.58), $cy),
        [System.Drawing.PointF]::new([single]($cx - $cw * 0.52), [single]($cy + $ch))
    )
    $g.DrawLines($dcPen, $pts)
    $dcPen.Dispose()

    # 外框微描边（仅大尺寸）
    if ($Profile.Stroke -gt 0) {
        $g.ResetClip()
        $bw = [single][Math]::Max(1.0, $s * $Profile.Stroke)
        $inset = [single]($bw / 2.0)
        $borderPath = New-RoundedPath -X $inset -Y $inset -W ([single]($s - $bw)) -H ([single]($s - $bw)) -Radius ([single][Math]::Max(1.0, $radius - $inset))
        $bPen = [System.Drawing.Pen]::new([System.Drawing.Color]::FromArgb(64, 255, 255, 255), $bw)
        $g.DrawPath($bPen, $borderPath)
        $bPen.Dispose()
        $borderPath.Dispose()
    }

    $clipPath.Dispose()
    $g.Dispose()
    return $bmp
}

function New-StateBitmap {
    param([int]$Size, $Gl, $Dc)
    $pr = Get-SizeProfile -Size $Size

    # 小尺寸走 4x 超采样再缩回来，边缘更锐利干净
    if ($Size -le 24) {
        $big = New-DualBadgeBitmap -Size ($Size * 4) -Gl $Gl -Dc $Dc -Profile $pr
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

    return New-DualBadgeBitmap -Size $Size -Gl $Gl -Dc $Dc -Profile $pr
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
    param([string]$Path, [string]$Bg, [string]$Fg, $Pairs)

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
            $icon = New-StateBitmap -Size $s -Gl $pair.Gl -Dc $pair.Dc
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

if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }

# 生成全部 12 组合：gemlatch-<gl>-<dc>.ico
foreach ($gl in $GlStates) {
    foreach ($dc in $DcStates) {
        $fileName = "gemlatch-{0}-{1}.ico" -f $gl.Name, $dc.Name
        Write-Ico -Path (Join-Path $OutDir $fileName) -Gl $gl -Dc $dc -Sizes $IcoSizes
    }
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

New-PreviewSheet -Path (Join-Path $OutDir 'preview-light.png') -Bg '#EEF2F7' -Fg '#334155' -Pairs $previewPairs
New-PreviewSheet -Path (Join-Path $OutDir 'preview-dark.png')  -Bg '#0B1220' -Fg '#CBD5E1' -Pairs $previewPairs
New-ZoomSheet -Path (Join-Path $OutDir 'preview-zoom16.png') -Size 16 -Zoom 12 -Pairs $previewPairs[0,1,4,5]
New-ZoomSheet -Path (Join-Path $OutDir 'preview-zoom20.png') -Size 20 -Zoom 10 -Pairs $previewPairs[0,1,4,5]

Get-ChildItem $OutDir -Filter 'gemlatch-*-*.ico' | ForEach-Object { "{0}  {1} bytes" -f $_.Name, $_.Length }
Get-ChildItem $OutDir -Filter 'preview-*.png' | ForEach-Object { "{0}  {1} bytes" -f $_.Name, $_.Length }
