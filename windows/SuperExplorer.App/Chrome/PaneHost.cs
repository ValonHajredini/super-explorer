using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Navigation;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Chrome;

/// <summary>Holds one pane's view: the first matching pane override, else the view registered for the pane's view mode.</summary>
public sealed class PaneHost
{
    private readonly Grid holder = new();
    private readonly StackPanel strips = new();
    private readonly PaneContext context;
    private string? currentId;
    private IPaneView? current;

    public PaneHost(Panel host, WindowContext window, PaneId pane)
    {
        // the strips (groups, launcher…) stack above the view
        holder.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        holder.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        holder.Children.Add(strips);
        host.Children.Add(holder);
        context = new PaneContext(window, pane);
        foreach (var top in window.Registry.PaneTops.Items)
            if (top.Create(context) is { } strip) strips.Children.Add(strip);
        window.Model.PaneChanged += id =>
        {
            if (id == context.PaneId) Show();
        };
        window.FocusActivePane = () => current?.FocusContent();
        _ = new ScrollKeeper(window, pane, () => current as IScrollStateful, host.DispatcherQueue);
        Show();
    }

    private void Show()
    {
        var registry = context.Window.Registry;
        var replaced = registry.PaneOverrides.Items.FirstOrDefault(o => o.Matches(context));
        var view = registry.Views[context.Pane.ViewMode] ?? registry.Views.Items[0];
        var id = replaced?.Id ?? view.Id;
        if (id == currentId) return; // the view that is up follows the model itself
        currentId = id;
        var made = current = replaced != null ? replaced.Create(context) : view.Create(context);
        for (var i = holder.Children.Count - 1; i >= 0; i--)
            if (!ReferenceEquals(holder.Children[i], strips)) holder.Children.RemoveAt(i);
        Grid.SetRow(made.Element, 1);
        holder.Children.Add(made.Element);
        made.FocusContent();
    }
}
