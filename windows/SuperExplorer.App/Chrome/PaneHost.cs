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
    private readonly Panel host;
    /// <summary>The strips above the view (<see cref="PaneTopContribution"/>), then the view itself in the row below.</summary>
    private readonly Grid layout = new();
    private readonly StackPanel tops = new();
    private readonly Grid content = new();
    private readonly PaneContext context;
    private string? currentId;
    private IPaneView? current;

    public PaneHost(Panel host, WindowContext window, PaneId pane)
    {
        this.host = host;
        context = new PaneContext(window, pane);
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        Grid.SetRow(content, 1);
        layout.Children.Add(tops);
        layout.Children.Add(content);
        host.Children.Add(layout);
        foreach (var strip in window.Registry.PaneTops.Items)
            if (strip.Create(context) is { } element) tops.Children.Add(element);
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
        content.Children.Clear();
        content.Children.Add(made.Element);
        made.FocusContent();
    }
}
