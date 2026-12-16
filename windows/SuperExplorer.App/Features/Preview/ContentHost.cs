using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace SuperExplorer.App.Features.Preview;

/// <summary>
/// Gives a renderer's element exactly the room the pane offers, whatever the element asks for, and clips what it draws: a renderer
/// can never widen the pane or push the title off it (the pane has ONE width).
/// </summary>
internal sealed class ContentHost : Panel
{
    protected override Size MeasureOverride(Size available)
    {
        var size = new Size(double.IsInfinity(available.Width) ? 0 : available.Width, double.IsInfinity(available.Height) ? 0 : available.Height);
        foreach (var child in Children) child.Measure(size);
        return size;
    }

    protected override Size ArrangeOverride(Size final)
    {
        foreach (var child in Children) child.Arrange(new Rect(0, 0, final.Width, final.Height));
        Clip = new RectangleGeometry { Rect = new Rect(0, 0, final.Width, final.Height) };
        return final;
    }
}
