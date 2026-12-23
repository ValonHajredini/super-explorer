using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>What the person can do on the map; every one of them is also a <see cref="Extensibility.Command"/> (see <c>SuperDropFeature</c>).</summary>
public static class SuperDropActions
{
    /// <summary>
    /// Opens Super Drop: the map that is already in this window comes forward, else a new tab right after the current one shows it. Opening it is
    /// what lets the service start (it never starts before).
    /// </summary>
    public static Task OpenAsync(WindowContext from)
    {
        SuperDropService.For(from.Services).Opened();
        if (from.Host is not { } host) return Task.CompletedTask;
        foreach (var tab in host.Tabs)
        {
            var found = tab.Context.Model.ActiveTab.Panes.Concat(tab.Context.Model.State.Tabs.SelectMany(t => t.Panes)).FirstOrDefault(p => p.IsSuperDrop);
            if (found is null) continue;
            host.ShowTab(tab);
            tab.Context.Model.ActivatePane(found.Id);
            return Task.CompletedTask;
        }
        var index = host.Tabs.ToList().FindIndex(t => ReferenceEquals(t.Context, from));
        host.Add(new BrowserState(from.Model.ActivePane.Path, PaneViewModes.SuperDrop), activate: true, index < 0 ? null : index + 1);
        return Task.CompletedTask;
    }

    /// <summary>Is there a map in this window (any tab)?</summary>
    public static bool HasMap(WindowContext window) => window.Host?.Tabs.Any(t => t.Context.Model.State.Tabs.SelectMany(x => x.Panes).Any(p => p.IsSuperDrop)) == true;

    public static Task SendAsync(WindowContext window, SuperDropService service, SuperDropId id) =>
        SuperDropSeams.SendFiles is { } send && service.Peer(id) is { CanSend: true } peer ? send(window, peer) : Task.CompletedTask;

    /// <summary>A computer was moved by the keyboard: one step (40 points) in a direction, or along the ray from this PC (§17.3).</summary>
    public static void Move(SuperDropService service, double dx, double dy)
    {
        if (service.Selected is not { } id || service.Peer(id) is not { } peer) return;
        var geometry = service.Geometry;
        var current = peer.Placement ?? geometry.PlacementAt(service.PointOf(peer, geometry));
        var others = service.Peers.Where(p => p.Id != id).Select(p => service.PointOf(p, geometry)).ToList();
        service.Place(id, geometry.Moved(current, dx, dy, others), geometry);
    }

    public static void MoveAlongRay(SuperDropService service, bool closer)
    {
        if (service.Selected is not { } id || service.Peer(id) is not { } peer) return;
        var geometry = service.Geometry;
        var current = peer.Placement ?? geometry.PlacementAt(service.PointOf(peer, geometry));
        var others = service.Peers.Where(p => p.Id != id).Select(p => service.PointOf(p, geometry)).ToList();
        service.Place(id, geometry.SteppedAlongRay(current, closer, others), geometry);
    }

    /// <summary>Reset Arrangement asks first (§17.1).</summary>
    public static async Task ResetAsync(WindowContext window)
    {
        var service = SuperDropService.For(window.Services);
        if (!service.HasHandPlaced) { service.ResetArrangement(); return; }
        if (await ConfirmAsync(window, "Reset the arrangement?", "Every computer goes back to the place the map gives it. Nothing else changes.", "Reset"))
            service.ResetArrangement();
    }

    /// <summary>A question with a safe answer: the close button is the default.</summary>
    public static async Task<bool> ConfirmAsync(WindowContext window, string title, string message, string yes)
    {
        if (window.Root?.XamlRoot is not { } xamlRoot) return false;
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root.ActualTheme, Title = title, Content = message,
            PrimaryButtonText = yes, CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close,
        };
        AutomationProperties.SetAutomationId(dialog, "dialog");
        try { return await dialog.ShowAsync() == ContentDialogResult.Primary; }
        catch (System.Runtime.InteropServices.COMException) { return false; }
    }
}

/// <summary>The right-click menus of the map and the list.</summary>
public static class SuperDropMenus
{
    public static MenuFlyoutItem Line(string id, string title, Action run, bool enabled = true)
    {
        var item = new MenuFlyoutItem { Text = title, IsEnabled = enabled };
        AutomationProperties.SetAutomationId(item, "superdrop.menu:" + id);
        item.Click += (_, _) => run();
        return item;
    }

    public static MenuFlyout ForPeer(WindowContext window, SuperDropService service, SuperDropPeerView peer)
    {
        var menu = new MenuFlyout();
        if (SuperDropSeams.SendFiles is not null)
            menu.Items.Add(Line("send", "Send files…", () => _ = SuperDropActions.SendAsync(window, service, peer.Id), peer.CanSend));
        foreach (var line in SuperDropSeams.NodeMenu.Items.Where(l => l.When?.Invoke(peer) ?? true))
        {
            var run = line.Run;
            menu.Items.Add(Line(line.Id, line.Title, () => _ = run(window, peer)));
        }
        if (menu.Items.Count > 0) menu.Items.Add(new MenuFlyoutSeparator());
        if (peer.Trusted) menu.Items.Add(Line("stop-trusting", "Stop trusting", () => service.StopTrusting(peer.Id)));
        menu.Items.Add(peer.Blocked
            ? Line("unblock", "Unblock", () => service.Unblock(peer.Id))
            : Line("block", "Block", () => service.Block(peer.Id)));
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Line("move-left", "Move left", () => { service.Selected = peer.Id; SuperDropActions.Move(service, -1, 0); }));
        menu.Items.Add(Line("move-right", "Move right", () => { service.Selected = peer.Id; SuperDropActions.Move(service, 1, 0); }));
        menu.Items.Add(Line("move-closer", "Move closer", () => { service.Selected = peer.Id; SuperDropActions.MoveAlongRay(service, true); }));
        menu.Items.Add(Line("move-farther", "Move farther", () => { service.Selected = peer.Id; SuperDropActions.MoveAlongRay(service, false); }));
        return menu;
    }

    public static MenuFlyout ForMe(WindowContext window, SuperDropService service)
    {
        var menu = new MenuFlyout();
        foreach (var mode in new[] { SuperDropVisibility.Everyone, SuperDropVisibility.Trusted, SuperDropVisibility.Nobody })
        {
            var item = new ToggleMenuFlyoutItem { Text = mode.ChoiceText(), IsChecked = service.Visibility == mode };
            AutomationProperties.SetAutomationId(item, "superdrop.menu:visibility." + mode.Token());
            var chosen = mode;
            item.Click += (_, _) => service.SetVisibility(chosen);
            menu.Items.Add(item);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Line("settings", "Name and colour…", () => _ = window.RunAsync("superdrop.settings")));
        if (service.MyAddressText is { } address)
            menu.Items.Add(Line("copy-address", "Copy address", () =>
            {
                var package = new Windows.ApplicationModel.DataTransfer.DataPackage();
                package.SetText(address);
                if (!service.AppServices.Environment.IsE2E) Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(package);
            }));
        return menu;
    }
}
