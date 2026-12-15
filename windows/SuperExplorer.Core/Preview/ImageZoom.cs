namespace SuperExplorer.Core;

/// <summary>The maths of the image preview: fit and zoom steps. A scale of 1 is 100 % (one image pixel per device-independent pixel).</summary>
public static class ImageZoom
{
    public const double Step = 25;
    public const double MinPercent = 25;
    public const double MaxPercent = 800;

    /// <summary>The size an image is shown at: EXIF orientations 5 to 8 are turned by a quarter, which swaps width and height.</summary>
    public static (double Width, double Height) DisplaySize(int width, int height, int orientation = 1) =>
        orientation is >= 5 and <= 8 ? (height, width) : (width, height);

    /// <summary>The size once turned clockwise by <paramref name="rotation"/> degrees (a multiple of 90).</summary>
    public static (double Width, double Height) RotatedSize((double Width, double Height) size, int rotation) =>
        Math.Abs(rotation) % 180 == 90 ? (size.Height, size.Width) : size;

    /// <summary>A quarter turn clockwise: 0, 90, 180, 270, 0.</summary>
    public static int RotateStep(int rotation) => (rotation + 90) % 360;

    /// <summary>The scale that fits the image inside the box. Never above 1: Fit shrinks a big image but does not blow a small one up.</summary>
    public static double FitScale((double Width, double Height) box, (double Width, double Height) natural)
    {
        if (natural.Width <= 0 || natural.Height <= 0 || box.Width <= 0 || box.Height <= 0) return 1;
        return Math.Min(1, Math.Min(box.Width / natural.Width, box.Height / natural.Height));
    }

    /// <summary>The next zoom percentage: the next multiple of 25 above (direction 1) or below (-1), within 25 to 800.</summary>
    public static double StepZoom(double percent, int direction)
    {
        var steps = percent / Step;
        var next = direction > 0 ? (Math.Floor(steps + 1e-9) + 1) * Step : (Math.Ceiling(steps - 1e-9) - 1) * Step;
        return Math.Min(MaxPercent, Math.Max(MinPercent, next));
    }

    /// <summary>"Fit" while fitted, else "125%".</summary>
    public static string Label(double? percent) => percent is { } p ? $"{(int)Math.Round(p)}%" : "Fit";

    public static string Dimensions(int width, int height) => $"{width} × {height}";

    /// <summary>The image toolbar's line: "800 × 600 · Fit" (just the zoom while the size is not known yet).</summary>
    public static string Status(string? dimensions, double? percent) => dimensions == null ? Label(percent) : $"{dimensions} · {Label(percent)}";
}

/// <summary>
/// In which passes the preview pane decodes a picture. A big photo is decoded small first (enough for the pane at Fit, and several
/// times as quick), so arrowing through photos shows each one at once and a picture stepped past costs little; then at full detail
/// for zooming, unless the selection has moved on meanwhile.
/// </summary>
public static class ImageDecodePlan
{
    /// <summary>The long side of the first pass: the widest pane (640) on a 2x display.</summary>
    public const int QuickSide = 1280;
    /// <summary>The long side of the detailed pass (64 MB of bitmap at most; a bigger picture keeps its real size for the zoom).</summary>
    public const int FullSide = 4096;
    /// <summary>A picture of more pixels than this is never decoded in the app: the shell's thumbnail stands in.</summary>
    public const long ShellOnlyPixels = 64_000_000;
    /// <summary>The detailed pass starts once the picture has been on screen this long: stepping through photos at any faster pace never pays for it.</summary>
    public const int DetailDelayMilliseconds = 150;

    /// <summary>
    /// The long sides to decode at, in order. Empty = the shell draws it. A picture that is not at least twice the quick pass (a
    /// screenshot, an icon) is decoded once, as it is; so is one whose size the header does not say.
    /// </summary>
    public static IReadOnlyList<int> Sides(int width, int height)
    {
        if (width <= 0 || height <= 0) return [FullSide];
        if ((long)width * height > ShellOnlyPixels) return [];
        var longSide = Math.Max(width, height);
        if (longSide < QuickSide * 2) return [longSide];
        return [QuickSide, Math.Min(longSide, FullSide)];
    }
}

/// <summary>EXIF orientation applied to decoded pixels (BGRA, 4 bytes a pixel), so the picture is upright whatever the camera was doing.</summary>
public static class PixelOrientation
{
    /// <summary>
    /// Orientation 1 = as stored; 2 mirrored; 3 turned 180; 4 flipped vertically; 5 transposed; 6 turned 90 clockwise; 7 transverse;
    /// 8 turned 90 counter-clockwise. Anything else is 1. Returns the same array for 1.
    /// </summary>
    public static (byte[] Bgra, int Width, int Height) Apply(byte[] bgra, int width, int height, int orientation)
    {
        if (orientation is < 2 or > 8 || width <= 0 || height <= 0 || bgra.Length < width * height * 4) return (bgra, width, height);
        var turned = orientation >= 5;
        int outWidth = turned ? height : width, outHeight = turned ? width : height;
        var result = new byte[outWidth * outHeight * 4];
        for (var y = 0; y < height; y++)
            for (var x = 0; x < width; x++)
            {
                int dx, dy;
                switch (orientation)
                {
                    case 2: dx = width - 1 - x; dy = y; break;
                    case 3: dx = width - 1 - x; dy = height - 1 - y; break;
                    case 4: dx = x; dy = height - 1 - y; break;
                    case 5: dx = y; dy = x; break;
                    case 6: dx = height - 1 - y; dy = x; break;
                    case 7: dx = height - 1 - y; dy = width - 1 - x; break;
                    default: dx = y; dy = width - 1 - x; break; // 8
                }
                Buffer.BlockCopy(bgra, (y * width + x) * 4, result, (dy * outWidth + dx) * 4, 4);
            }
        return (result, outWidth, outHeight);
    }
}
