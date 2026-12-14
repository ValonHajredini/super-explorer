using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.Navigation;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>The details view's half of the scroll memory: the top row and how far it is scrolled out.</summary>
public sealed partial class DetailsListView : IScrollStateful
{
    public ScrollState? SaveScrollState()
    {
        if (rows.Count == 0 || Find<ScrollViewer>(List) is not { } viewer || List.ItemsPanelRoot is not ItemsStackPanel panel) return null;
        var first = panel.FirstVisibleIndex;
        if (first < 0 || first >= rows.Count) return null;
        return new ScrollState("list", rows[first].Entry.Path, TopOf(first, viewer) ?? 0, viewer.VerticalOffset);
    }

    public void RestoreScrollState(ScrollState state)
    {
        if (state.ViewMode != "list") return;
        if (!IsLoaded)
        {
            void Once(object sender, RoutedEventArgs e)
            {
                Loaded -= Once;
                RestoreScrollState(state);
            }
            Loaded += Once;
            return;
        }
        List.UpdateLayout(); // a selection scrolled into view earlier happens now, before we decide where to be
        if (Find<ScrollViewer>(List) is not { } viewer) return;
        var index = rows.FindIndex(row => PathUtil.Same(row.Entry.Path, state.Anchor));
        if (index < 0)
        {
            viewer.ChangeView(null, state.Y, null, disableAnimation: true);
            return;
        }
        // bring the row into the realised range, then put its top where it was
        List.ScrollIntoView(rows[index], ScrollIntoViewAlignment.Leading);
        List.UpdateLayout();
        if (TopOf(index, viewer) is { } top) viewer.ChangeView(null, viewer.VerticalOffset + top - state.Offset, null, disableAnimation: true);
    }

    private double? TopOf(int index, ScrollViewer viewer) =>
        List.ContainerFromIndex(index) is UIElement row ? row.TransformToVisual(viewer).TransformPoint(default).Y : null;

    private static T? Find<T>(DependencyObject under) where T : DependencyObject
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(under); i++)
        {
            var child = VisualTreeHelper.GetChild(under, i);
            if ((child as T ?? Find<T>(child)) is { } found) return found;
        }
        return null;
    }
}
