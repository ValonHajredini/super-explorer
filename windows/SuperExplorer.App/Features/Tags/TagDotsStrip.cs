using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Tags;

/// <summary>
/// The coloured dots beside a file's name: one per distinct colour, at most three, overlapping like Explorer-style tag dots. No size and
/// collapsed while the file has none (so a row without tags costs nothing). A plain <see cref="Canvas"/>: made once per row element and
/// set again by <see cref="Show"/> as the row is reused.
/// </summary>
public sealed class TagDotsStrip : Canvas
{
    public const double Diameter = 10, Step = 7;

    public TagDotsStrip()
    {
        Visibility = Visibility.Collapsed;
        VerticalAlignment = VerticalAlignment.Center;
        IsHitTestVisible = false;
    }

    /// <summary>The colours drawn now (tests read them).</summary>
    public IReadOnlyList<TagColor> Colors { get; private set; } = [];

    public void Show(IReadOnlyList<FileTag>? tags)
    {
        var colors = tags == null ? [] : TagDots.Colors(tags);
        if (colors.SequenceEqual(Colors)) return;
        Colors = colors;
        Children.Clear();
        if (colors.Count == 0)
        {
            Visibility = Visibility.Collapsed;
            Width = 0;
            return;
        }
        Visibility = Visibility.Visible;
        Width = Diameter + Step * (colors.Count - 1);
        Height = Diameter + 2;
        for (var i = 0; i < colors.Count; i++)
        {
            var dot = new Ellipse
            {
                Width = Diameter, Height = Diameter, Fill = new SolidColorBrush(Rgb(colors[i])),
                // the ring parts overlapping dots from one another, in the colour of the card the row sits on
                Stroke = (Brush)Application.Current.Resources["ControlSolidFillColorDefaultBrush"], StrokeThickness = 1,
            };
            SetLeft(dot, i * Step);
            SetTop(dot, 1);
            SetZIndex(dot, colors.Count - i); // the first colour on top, as Explorer-style lists draw the newest at the back
            Children.Add(dot);
        }
    }

    public static Windows.UI.Color Rgb(TagColor color)
    {
        var rgb = color.Rgb();
        return ColorHelper.FromArgb(255, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);
    }
}

/// <summary>The words that go with a file's dots, for the Tags column, the tooltip and Narrator.</summary>
internal static class TagLooks
{
    public static string Names(IReadOnlyList<FileTag>? tags) => tags == null || tags.Count == 0 ? "" : TagDots.Names(tags);
    public static string? Label(IReadOnlyList<FileTag>? tags) => tags == null || tags.Count == 0 ? null : "Tags: " + TagDots.Names(tags);
}
