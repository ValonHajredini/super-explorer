using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// Send from anywhere (§18): the right-click submenu, the File menu, a drop on a computer, the Drop Stack's button, the command palette and the map's
/// choose mode all end in <see cref="SuperDropSending.SendPaths"/>. A drop is always a copy: nothing here moves, trashes or journals a file of the sender.
/// </summary>
public static class SuperDropSendAnywhere
{
    public const int Slots = SuperDropMenuList.MenuCap;

    /// <summary>The computers the menus offer now. A person who never opened Super Drop sees none (and nothing is started to look).</summary>
    public static SuperDropMenuList.Result List(WindowContext window)
    {
        var service = SuperDropService.For(window.Services);
        if (!service.IsInUse) return new([], 0);
        return SuperDropMenuList.Build(service.Peers.Select(p => new SuperDropMenuList.Candidate(p.Id, SuperDropExchanges.Plain(p.Name), p.Trusted, p.Blocked, p.Offline ? p.LastSeen ?? DateTimeOffset.MinValue : null)));
    }

    /// <summary>What the selection may send: files and folders that exist.</summary>
    public static IReadOnlyList<string> Sendable(CommandContext c) =>
        c.Selection.Count == 0 ? [] : SuperDropSendable.Items(c.Selection.Select(e => e.Path), SuperDropSending.Exists);

    public static string Name(IReadOnlyList<string> paths) => SuperDropSendText.What(paths.Select(Path.GetFileName).Select(n => n ?? "").ToList());

    // ---- the commands: fixed slots (a menu cannot hold a command that comes and goes)

    public static void Register(AppRegistry app)
    {
        for (var slot = 1; slot <= Slots; slot++)
        {
            var at = slot;
            app.Commands.Add(new Command("superdrop.send-to." + at, 700 + at, "Send to a computer", c => SendTo(c, at, "menu"))
            {
                When = c => Entry(c.Window, at) is { IsEnabled: true } && Sendable(c).Count > 0,
                MenuTitle = c => Entry(c.Window, at) is { } e ? e.Name : "",
                MenuHidden = c => Entry(c.Window, at) is null || Sendable(c).Count == 0,
                Checked = c => Entry(c.Window, at)?.IsTrusted == true,
                Menu = new MenuPlacement("File", 46, SuperDropSendText.SubmenuTitle),
            });
        }
        app.Commands.Add(new Command("superdrop.send-nobody", 720, SuperDropSendText.NobodyNearby, _ => Task.CompletedTask)
        {
            When = _ => false, MenuHidden = c => !Offers(c) || !SuperDropService.For(c.Window.Services).IsInUse || List(c.Window).Entries.Count > 0,
            Menu = new MenuPlacement("File", 46, SuperDropSendText.SubmenuTitle),
        });
        app.Commands.Add(new Command("superdrop.send-others", 721, SuperDropSendText.OtherComputers, c => Choose(c))
        {
            When = c => Sendable(c).Count > 0, MenuHidden = c => !Offers(c) || List(c.Window).Entries.Count == 0,
            Menu = new MenuPlacement("File", 46, SuperDropSendText.SubmenuTitle),
        });
        app.Commands.Add(new Command("superdrop.send-open", 722, SuperDropSendText.OpenSuperDrop, c => SuperDropActions.OpenAsync(c.Window))
        {
            MenuHidden = c => !Offers(c) || SuperDropService.For(c.Window.Services).IsInUse,
            Menu = new MenuPlacement("File", 46, SuperDropSendText.SubmenuTitle),
        });
        app.Commands.Add(new Command("superdrop.send-choose", 723, SuperDropSendText.ChooseCommandTitle, c => Choose(c))
        {
            When = c => Sendable(c).Count > 0, MenuHidden = c => !Offers(c),
            Menu = new MenuPlacement("File", 46),
        });

        // the right-click menu: the same lines, one submenu, next to Share
        app.ContextMenuItems.Add(new ContextMenuContribution("superdrop.send", 26, ContextMenuGroup.Extras, MenuTarget.Items)
        {
            Title = SuperDropSendText.SubmenuTitle,
            When = Offers,
            Submenu = _ =>
            [
                .. Enumerable.Range(1, Slots).Select(i => "superdrop.send-to." + i), "superdrop.send-nobody", "superdrop.send-others", "superdrop.send-open",
            ],
        });
    }

    private static bool Offers(CommandContext c) => Sendable(c).Count > 0;

    private static SuperDropMenuList.Entry? Entry(WindowContext window, int slot)
    {
        var list = List(window);
        return slot <= list.Entries.Count ? list.Entries[slot - 1] : null;
    }

    private static Task SendTo(CommandContext c, int slot, string via)
    {
        if (Entry(c.Window, slot) is not { } entry || SuperDropService.For(c.Window.Services).Peer(entry.Id) is not { } peer) return Task.CompletedTask;
        SuperDropSending.SendPaths(c.Window, peer, Sendable(c), via);
        return Task.CompletedTask;
    }

    private static async Task Choose(CommandContext c)
    {
        var paths = Sendable(c);
        if (paths.Count == 0) return;
        await SuperDropActions.OpenAsync(c.Window);
        SuperDropExchanges.For(c.Window.Services).BeginChoose(paths);
    }

    // ---- the drop on a computer (map nodes)

    /// <summary>Makes a node take a drop: a copy, never a move; refused (by its cursor) for a computer that cannot be sent to.</summary>
    public static void MakeDropTarget(WindowContext window, FrameworkElement node, Func<SuperDropPeerView?> current)
    {
        node.AllowDrop = true;
        node.DragOver += async (_, e) =>
        {
            var deferral = e.GetDeferral();
            try
            {
                if (current() is not { } peer) return;
                var offered = e.DataView.Contains(Windows.ApplicationModel.DataTransfer.StandardDataFormats.StorageItems);
                if (offered && peer.CanSend)
                {
                    e.AcceptedOperation = Windows.ApplicationModel.DataTransfer.DataPackageOperation.Copy;
                    e.DragUIOverride.Caption = $"Send to {SuperDropExchanges.Plain(peer.Name)}";
                    e.DragUIOverride.IsGlyphVisible = true;
                    SuperDropExchanges.For(window.Services).DropTarget = peer.Id;
                }
                else e.AcceptedOperation = Windows.ApplicationModel.DataTransfer.DataPackageOperation.None;
                await Task.CompletedTask;
            }
            finally { deferral.Complete(); }
        };
        node.DragLeave += (_, _) => SuperDropExchanges.For(window.Services).DropTarget = null;
        node.Drop += async (_, e) =>
        {
            var deferral = e.GetDeferral();
            try
            {
                SuperDropExchanges.For(window.Services).DropTarget = null;
                if (current() is not { } peer || !peer.CanSend || !e.DataView.Contains(Windows.ApplicationModel.DataTransfer.StandardDataFormats.StorageItems)) return;
                var items = await e.DataView.GetStorageItemsAsync();
                e.AcceptedOperation = Windows.ApplicationModel.DataTransfer.DataPackageOperation.Copy;
                SuperDropSending.SendPaths(window, peer, items.Select(i => i.Path).Where(p => !string.IsNullOrEmpty(p)).ToList(), "drop");
            }
            finally { deferral.Complete(); }
        };
    }

    // ---- the Drop Stack's button

    public static FrameworkElement? StackButton(WindowContext window, Func<IReadOnlyList<string>> roots)
    {
        var service = SuperDropService.For(window.Services);
        if (!service.IsInUse) return null; // a person who never used Super Drop sees nothing of it here
        var button = new DropDownButton { Content = "Send with Super Drop", HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left, FontSize = 12 };
        AutomationProperties.SetAutomationId(button, "dropstack.send");
        var flyout = new MenuFlyout();
        flyout.Opening += (_, _) =>
        {
            flyout.Items.Clear();
            var list = List(window);
            if (list.Entries.Count == 0) flyout.Items.Add(new MenuFlyoutItem { Text = SuperDropSendText.NobodyNearby, IsEnabled = false });
            foreach (var entry in list.Entries)
            {
                var item = new MenuFlyoutItem { Text = entry.Name + (entry.IsTrusted ? "  ✓" : ""), IsEnabled = entry.IsEnabled };
                AutomationProperties.SetAutomationId(item, "dropstack.send:" + entry.Id.Text);
                var id = entry.Id;
                item.Click += (_, _) => SendStack(window, id, roots());
                flyout.Items.Add(item);
            }
        };
        button.Flyout = flyout;
        return button;
    }

    /// <summary>What the stack holds is sent as a copy: the stack itself is never changed.</summary>
    public static void SendStack(WindowContext window, SuperDropId id, IReadOnlyList<string> roots)
    {
        var service = SuperDropService.For(window.Services);
        if (service.Peer(id) is { } peer) SuperDropSending.SendPaths(window, peer, roots, "dropstack");
    }
}
