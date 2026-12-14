using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;

namespace SuperExplorer.App.Chrome;

/// <summary>The menu bar, built from the commands that have a menu placement.</summary>
public static class MenuBarBuilder
{
    private static readonly string[] MenuOrder = ["File", "Edit", "View", "Go"];

    public static void Build(MenuBar bar, WindowContext window)
    {
        var menus = window.Registry.Commands.Items.Where(c => c.Menu != null).GroupBy(c => c.Menu!.Menu)
            .OrderBy(g => Array.IndexOf(MenuOrder, g.Key) is var i && i >= 0 ? i : MenuOrder.Length);
        foreach (var commands in menus)
        {
            var menu = new MenuBarItem { Title = commands.Key };
            AutomationProperties.SetAutomationId(menu, "menu." + commands.Key.ToLowerInvariant());
            var refresh = new List<Action>();
            int? group = null;
            foreach (var command in commands.OrderBy(c => c.Menu!.Group).ThenBy(c => c.Order))
            {
                if (group != null && group != command.Menu!.Group) menu.Items.Add(new MenuFlyoutSeparator());
                group = command.Menu!.Group;
                MenuFlyoutItem item = command.Checked != null ? new ToggleMenuFlyoutItem() : new MenuFlyoutItem();
                item.Text = command.Title;
                // shown only: the key router runs the shortcut, so it works with the menu closed and never twice
                if (command.Keys is { } keys) item.KeyboardAcceleratorTextOverride = keys.ToString();
                AutomationProperties.SetAutomationId(item, "command:" + command.Id);
                item.Click += (_, _) => _ = window.RunAsync(command.Id);
                menu.Items.Add(item);
                refresh.Add(() =>
                {
                    var context = window.CommandContext();
                    item.IsEnabled = command.IsEnabled(context);
                    if (item is ToggleMenuFlyoutItem toggle) toggle.IsChecked = command.Checked!(context);
                });
            }
            // a MenuBarItem says nothing when it opens: refresh whenever the state may have changed
            void Refresh()
            {
                foreach (var action in refresh) action();
            }
            window.Model.PaneChanged += _ => Refresh();
            window.Model.SelectionChanged += _ => Refresh();
            Refresh();
            bar.Items.Add(menu);
        }
    }
}
