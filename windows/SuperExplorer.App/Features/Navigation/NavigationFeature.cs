using System.Runtime.CompilerServices;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Navigation;

/// <summary>
/// Go ▸ Back (Alt+Left), Forward (Alt+Right), Up (Alt+Up), Address bar (Ctrl+L), and the bar above the pane that has them as
/// buttons beside the crumbs. Back and Forward bring a folder back as it was left.
/// </summary>
public sealed class NavigationFeature : Feature
{
    private readonly ConditionalWeakTable<WindowContext, NavigationBar> bars = [];

    public override void Register(AppRegistry app)
    {
        app.Commands.Add(new Command("go.back", 10, "Back", c => c.Window.Model.GoBackAsync(c.PaneId))
        {
            Keys = KeyChord.Parse("alt+left"),
            Menu = new MenuPlacement("Go"),
            When = c => c.Pane.CanGoBack,
        });
        app.Commands.Add(new Command("go.forward", 11, "Forward", c => c.Window.Model.GoForwardAsync(c.PaneId))
        {
            Keys = KeyChord.Parse("alt+right"),
            Menu = new MenuPlacement("Go"),
            When = c => c.Pane.CanGoForward,
        });
        app.Commands.Add(new Command("go.enclosing", 12, "Up", c => c.Window.Model.GoUpAsync(c.PaneId))
        {
            Keys = KeyChord.Parse("alt+up"),
            Menu = new MenuPlacement("Go"),
            When = c => c.Pane.CanGoUp,
        });
        app.Commands.Add(new Command("go.edit-path", 20, "Type a path", c =>
        {
            if (bars.TryGetValue(c.Window, out var bar)) bar.BeginEditing();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+l"),
            Menu = new MenuPlacement("Go", 1),
        });

        app.TopBars.Add(new TopBarContribution("navigation.bar", 10, window =>
        {
            var bar = new NavigationBar(window);
            bars.AddOrUpdate(window, bar);
            return bar;
        }));
    }
}
