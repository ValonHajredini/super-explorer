using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace SuperExplorer.App.E2E;

internal sealed partial class E2EDriver
{
    /// <summary>
    /// <c>{"cmd": "menu", "path": ["View", "Hidden items"], "perform": true}</c>: the real line of the menu bar, chosen the way assistive
    /// technology chooses it — the menu is never opened.
    /// </summary>
    private async Task<object> MenuAsync(JsonElement request)
    {
        var context = Target(request).Context;
        var path = request.GetProperty("path").EnumerateArray().Select(e => e.GetString()!).ToList();
        var perform = !request.TryGetProperty("perform", out var p) || p.ValueKind != JsonValueKind.False;
        var bar = (context.Root is { } root ? Find<MenuBar>(root) : null)
            ?? throw new InvalidOperationException("the window has no menu bar");

        var items = bar.Items.FirstOrDefault(m => Same(m.Title, path[0]))?.Items;
        MenuFlyoutItemBase? line = null;
        foreach (var title in path.Skip(1))
        {
            line = items?.FirstOrDefault(i => Same((i as MenuFlyoutItem)?.Text ?? (i as MenuFlyoutSubItem)?.Text, title));
            items = (line as MenuFlyoutSubItem)?.Items;
        }
        if (line is not MenuFlyoutItem item)
            return new { found = false, enabled = false, @checked = false, performed = false, title = (string?)null, key = (string?)null };

        var enabled = item.IsEnabled;
        if (perform && enabled)
        {
            var peer = FrameworkElementAutomationPeer.CreatePeerForElement(item);
            if (item is ToggleMenuFlyoutItem) ((IToggleProvider)peer.GetPattern(PatternInterface.Toggle)).Toggle();
            else ((IInvokeProvider)peer.GetPattern(PatternInterface.Invoke)).Invoke();
            await Task.Yield();
        }
        return new
        {
            found = true,
            enabled,
            @checked = item is ToggleMenuFlyoutItem { IsChecked: true },
            performed = perform && enabled,
            title = (string?)item.Text,
            key = (string?)item.KeyboardAcceleratorTextOverride,
        };
    }

    /// <summary><c>{"cmd": "command", "commandId": "view.refresh"}</c>: a registered command on the active pane, skipped when disabled.</summary>
    private async Task<object> CommandAsync(JsonElement request)
    {
        var context = Target(request).Context.CommandContext();
        var id = request.GetProperty("commandId").GetString()!;
        if (registry.Commands[id] is not { } command) return new { found = false, performed = false };
        if (!command.IsEnabled(context) || context.Window.ModalOpen) return new { found = true, performed = false };
        // a command that asks the user something stays unfinished until answered: do not wait for that
        var run = command.Run(context);
        if (await Task.WhenAny(run, Task.Delay(TimeSpan.FromSeconds(2))) == run) await run;
        return new { found = true, performed = true };
    }

    private static bool Same(string? a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);

    private static T? Find<T>(DependencyObject root) where T : DependencyObject
    {
        if (root is T found) return found;
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
            if (Find<T>(VisualTreeHelper.GetChild(root, i)) is { } child) return child;
        return null;
    }
}
