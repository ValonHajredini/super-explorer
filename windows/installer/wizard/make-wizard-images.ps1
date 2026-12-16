<#
  Cuts the two pictures Codex drew (wizard-side-art.png, wizard-tile-art.png: no words in them) into the BMP sizes Inno Setup's
  modern wizard wants at 100 / 125 / 150 / 200 % scaling, so the installer is sharp on every display.
  Run from anywhere:  pwsh windows\installer\wizard\make-wizard-images.ps1
#>
Add-Type -AssemblyName System.Drawing
$here = $PSScriptRoot

function Save-Scaled([string]$Source, [int]$CropWidthRatioNum, [int]$CropWidthRatioDen, [double]$LeftShare, [int[]]$Sizes, [string]$Pattern, [int]$BaseW, [int]$BaseH) {
    $image = [System.Drawing.Image]::FromFile((Join-Path $here $Source))
    try {
        # the part of the picture with the shape of the wizard's slot (full height, a share of the width, or the whole picture)
        $cropH = $image.Height
        $cropW = [int][Math]::Min($image.Width, [Math]::Round($cropH * $BaseW / $BaseH))
        $x = [int][Math]::Round(($image.Width - $cropW) * $LeftShare)
        foreach ($scale in $Sizes) {
            $w = [int][Math]::Round($BaseW * $scale / 100); $h = [int][Math]::Round($BaseH * $scale / 100)
            $bitmap = New-Object System.Drawing.Bitmap $w, $h, ([System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
            $g = [System.Drawing.Graphics]::FromImage($bitmap)
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
            $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            $g.Clear([System.Drawing.Color]::White)
            $g.DrawImage($image, (New-Object System.Drawing.Rectangle 0, 0, $w, $h), $x, 0, $cropW, $cropH, [System.Drawing.GraphicsUnit]::Pixel)
            $g.Dispose()
            $bitmap.Save((Join-Path $here ($Pattern -f $w, $h)), [System.Drawing.Imaging.ImageFormat]::Bmp)
            $bitmap.Dispose()
        }
    } finally { $image.Dispose() }
}

$scales = 100, 125, 150, 200
Save-Scaled 'wizard-side-art.png' 0 0 0.12 $scales 'side-{0}x{1}.bmp' 164 314
Save-Scaled 'wizard-tile-art.png' 0 0 0.5 $scales 'tile-{0}x{1}.bmp' 55 55
