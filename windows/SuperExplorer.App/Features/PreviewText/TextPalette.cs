using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;
using Windows.UI;

namespace SuperExplorer.App.Features.TextPreview;

/// <summary>The colours of code, one table for the light theme and one for the dark; text itself keeps the theme's own foreground.</summary>
internal sealed class TextPalette
{
    private readonly Dictionary<SyntaxKind, SolidColorBrush> brushes = [];
    private readonly bool dark;

    public TextPalette(ElementTheme theme) => dark = theme == ElementTheme.Dark;

    public SolidColorBrush Highlight => Make(dark ? Color.FromArgb(0x66, 0xFF, 0xD0, 0x40) : Color.FromArgb(0x88, 0xFF, 0xE0, 0x60));
    public SolidColorBrush CurrentHighlight => Make(dark ? Color.FromArgb(0xCC, 0xFF, 0x9A, 0x20) : Color.FromArgb(0xCC, 0xFF, 0xA8, 0x30));
    public SolidColorBrush Quiet => Make(dark ? Color.FromArgb(0x99, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x99, 0, 0, 0));
    public SolidColorBrush CodeBackground => Make(dark ? Color.FromArgb(0x30, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x14, 0, 0, 0));
    public SolidColorBrush Line => Make(dark ? Color.FromArgb(0x40, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x30, 0, 0, 0));

    public static SolidColorBrush Make(Color color) => new(color);

    /// <summary>The brush of a kind, or null for the theme's own text colour.</summary>
    public Brush? For(SyntaxKind kind)
    {
        if (brushes.TryGetValue(kind, out var found)) return found;
        var color = dark ? Dark(kind) : Light(kind);
        return brushes[kind] = new SolidColorBrush(color);
    }

    private static Color Rgb(int hex) => Color.FromArgb(0xFF, (byte)(hex >> 16), (byte)(hex >> 8), (byte)hex);

    private static Color Dark(SyntaxKind kind) => Rgb(kind switch
    {
        SyntaxKind.Keyword => 0xFF7AB2, SyntaxKind.Type => 0xDABAFF, SyntaxKind.String => 0xFF8170, SyntaxKind.Number => 0xD9C97C,
        SyntaxKind.Comment => 0x7F8C98, SyntaxKind.Function => 0x6BDFFF, SyntaxKind.Attribute => 0xFFA14F, SyntaxKind.Literal => 0xB281EB,
        SyntaxKind.Property => 0x78C2B3, SyntaxKind.Tag => 0xFF7AB2, SyntaxKind.Variable => 0xFFA14F, SyntaxKind.Heading => 0x6BDFFF,
        SyntaxKind.Link => 0x75B7FF, SyntaxKind.Emphasis => 0xFFA14F, SyntaxKind.Inserted => 0x6FD08C, SyntaxKind.Deleted => 0xFF8170,
        _ => 0xFFA14F, // Meta
    });

    private static Color Light(SyntaxKind kind) => Rgb(kind switch
    {
        SyntaxKind.Keyword => 0x9B2393, SyntaxKind.Type => 0x703DAA, SyntaxKind.String => 0xC41A16, SyntaxKind.Number => 0x1C00CF,
        SyntaxKind.Comment => 0x6C7986, SyntaxKind.Function => 0x0F68A0, SyntaxKind.Attribute => 0x815F03, SyntaxKind.Literal => 0x4B21B0,
        SyntaxKind.Property => 0x326D74, SyntaxKind.Tag => 0x9B2393, SyntaxKind.Variable => 0x815F03, SyntaxKind.Heading => 0x0F68A0,
        SyntaxKind.Link => 0x0B4F79, SyntaxKind.Emphasis => 0x815F03, SyntaxKind.Inserted => 0x1E7B34, SyntaxKind.Deleted => 0xC41A16,
        _ => 0x643820, // Meta
    });
}
