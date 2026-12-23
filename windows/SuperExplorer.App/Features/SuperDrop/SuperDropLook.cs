using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using SuperExplorer.Core.SuperDrop;
using Windows.UI;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// How Super Drop draws: system brushes of the element's own theme (a pinned light or dark window must not borrow the system's), the eight colours
/// of the pictures, and the picture of an ID (§4) as a small grid of squares. High contrast uses the text colour for everything.
/// </summary>
public static class SuperDropLook
{
    /// <summary>The eight hues, light theme then dark theme (Windows' own palette: the dark ones are the lighter shades).</summary>
    private static readonly (Color Light, Color Dark)[] Hues =
    [
        (Color.FromArgb(255, 0xD1, 0x34, 0x38), Color.FromArgb(255, 0xFF, 0x99, 0xA4)), // red
        (Color.FromArgb(255, 0xCA, 0x50, 0x10), Color.FromArgb(255, 0xF7, 0x63, 0x0C)), // orange
        (Color.FromArgb(255, 0xC1, 0x9C, 0x00), Color.FromArgb(255, 0xFC, 0xE1, 0x00)), // yellow
        (Color.FromArgb(255, 0x10, 0x7C, 0x10), Color.FromArgb(255, 0x6C, 0xCB, 0x5F)), // green
        (Color.FromArgb(255, 0x03, 0x83, 0x87), Color.FromArgb(255, 0x00, 0xB7, 0xC3)), // teal
        (Color.FromArgb(255, 0x00, 0x63, 0xB1), Color.FromArgb(255, 0x60, 0xCD, 0xFF)), // blue
        (Color.FromArgb(255, 0x87, 0x64, 0xB8), Color.FromArgb(255, 0xB4, 0xA0, 0xFF)), // purple
        (Color.FromArgb(255, 0xC2, 0x39, 0xB3), Color.FromArgb(255, 0xFF, 0x8F, 0xD0)), // pink
    ];

    public static bool IsHighContrast => new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast;

    /// <summary>A system brush by name, in the theme <paramref name="scope"/> is drawn in.</summary>
    public static Brush Brush(FrameworkElement scope, string key)
    {
        // WinUI's own dictionaries are "Default" (the dark values), "Light" and "HighContrast"
        string[] themes = scope.ActualTheme == ElementTheme.Dark ? ["Dark", "Default"] : ["Light"];
        foreach (var theme in themes)
            if (Find(Application.Current.Resources, theme, key) is Brush found) return found;
        return (Brush)Application.Current.Resources[key];
    }

    private static object? Find(ResourceDictionary dictionary, string theme, string key)
    {
        if (dictionary.ThemeDictionaries.TryGetValue(theme, out var themed) && themed is ResourceDictionary inner && inner.TryGetValue(key, out var value)) return value;
        if (dictionary.TryGetValue(key, out value)) return value;
        foreach (var merged in dictionary.MergedDictionaries)
            if (Find(merged, theme, key) is { } found) return found;
        return null;
    }

    public static Brush HueBrush(FrameworkElement scope, int hue, bool grey)
    {
        if (grey || IsHighContrast) return Brush(scope, grey ? "TextFillColorDisabledBrush" : "TextFillColorPrimaryBrush");
        var (light, dark) = Hues[Math.Clamp(hue, 0, Hues.Length - 1)];
        return new SolidColorBrush(scope.ActualTheme == ElementTheme.Dark ? dark : light);
    }

    /// <summary>The picture of an ID: five rows of five squares, mirrored (§4), in the computer's colour; grey when the computer is away.</summary>
    public static FrameworkElement Identicon(FrameworkElement scope, SuperDropIdenticon icon, double cell, bool grey = false)
    {
        var gap = Math.Max(1, Math.Round(cell * 0.3));
        var size = 5 * cell + 4 * gap;
        var canvas = new Canvas { Width = size, Height = size, IsHitTestVisible = false };
        var brush = HueBrush(scope, icon.DrawnHueIndex, grey);
        for (var row = 0; row < 5; row++)
            for (var column = 0; column < 5; column++)
            {
                if (!icon.Cells[row][column]) continue;
                var square = new Rectangle { Width = cell, Height = cell, RadiusX = cell * 0.2, RadiusY = cell * 0.2, Fill = brush };
                Canvas.SetLeft(square, column * (cell + gap));
                Canvas.SetTop(square, row * (cell + gap));
                canvas.Children.Add(square);
            }
        return canvas;
    }

    /// <summary>The round plate a picture sits on (a card, as the system draws them); <paramref name="selected"/> rings it in the accent colour.</summary>
    public static Grid Disc(FrameworkElement scope, FrameworkElement picture, double diameter, bool selected, bool dashed = false)
    {
        var plate = new Ellipse
        {
            Width = diameter, Height = diameter,
            Fill = Brush(scope, "CardBackgroundFillColorDefaultBrush"),
            Stroke = Brush(scope, selected ? "AccentFillColorDefaultBrush" : IsHighContrast ? "TextFillColorPrimaryBrush" : "CardStrokeColorDefaultBrush"),
            StrokeThickness = selected ? 3 : 1,
            StrokeDashArray = dashed ? [3, 3] : null,
        };
        var grid = new Grid { Width = diameter, Height = diameter };
        grid.Children.Add(plate);
        picture.HorizontalAlignment = HorizontalAlignment.Center;
        picture.VerticalAlignment = VerticalAlignment.Center;
        grid.Children.Add(picture);
        return grid;
    }

    public static TextBlock Text(FrameworkElement scope, string text, string style = "BodyTextBlockStyle", string brush = "TextFillColorPrimaryBrush", bool bold = false)
    {
        var block = new TextBlock
        {
            Text = text, Style = (Style)Application.Current.Resources[style], Foreground = Brush(scope, brush),
            TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap, HorizontalAlignment = HorizontalAlignment.Center,
        };
        if (bold) block.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        return block;
    }

    public static FontIcon Glyph(FrameworkElement scope, string glyph, double size, string brush) =>
        new() { Glyph = glyph, FontSize = size, Foreground = Brush(scope, brush), VerticalAlignment = VerticalAlignment.Center };

    /// <summary>The tick that says a computer is trusted.</summary>
    public static FontIcon TrustedMark(FrameworkElement scope) => Glyph(scope, "\uE930", 14, "SystemFillColorSuccessBrush");

    public static string ColourWord(string hue) => char.ToUpperInvariant(hue[0]) + hue[1..];
}
