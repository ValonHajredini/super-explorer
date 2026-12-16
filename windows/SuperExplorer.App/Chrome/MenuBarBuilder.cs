using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;

namespace SuperExplorer.App.Chrome;

/// <summary>The menu bar, built from the commands that have a menu placement.</summary>
public static class MenuBarBuilder
{
    private static readonly string[] MenuOrder = ["File", "Edit", "View", "Go", "Help"];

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
            var submenus = new Dictionary<string, (MenuFlyoutSubItem Item, int Group)>();
            foreach (var command in commands.OrderBy(c => c.Menu!.Group).ThenBy(c => c.Order))
            {
                MenuFlyoutSubItem? sub = null;
                if (command.Menu!.Submenu is { } title)
                {
                    if (!submenus.TryGetValue(title, out var made))
                    {
                        if (group != null && group != command.Menu.Group) menu.Items.Add(new MenuFlyoutSeparator());
                        made = (new MenuFlyoutSubItem { Text = title }, command.Menu.Group);
                        AutomationProperties.SetAutomationId(made.Item, "menu." + commands.Key.ToLowerInvariant() + "." + title.ToLowerInvariant().Replace(' ', '-'));
                        menu.Items.Add(made.Item);
                        submenus[title] = made;
                        group = command.Menu.Group;
                    }
                    sub = made.Item;
                    // groups inside a submenu are told apart by a separator too
                    if (made.Group != command.Menu.Group)
                    {
                        sub.Items.Add(new MenuFlyoutSeparator());
                        submenus[title] = (sub, command.Menu.Group);
                    }
                }
                else
                {
                    if (group != null && group != command.Menu.Group) menu.Items.Add(new MenuFlyoutSeparator());
                    group = command.Menu.Group;
                }
                MenuFlyoutItem item = command.Checked != null ? new ToggleMenuFlyoutItem() : new MenuFlyoutItem();
                item.Text = command.Title;
                // shown only: the key router runs the shortcut, so it works with the menu closed and never twice
                if (command.Keys is { } keys) item.KeyboardAcceleratorTextOverride = keys.ToString();
                AutomationProperties.SetAutomationId(item, "command:" + command.Id);
                item.Click += (_, _) => _ = window.RunAsync(command.Id);
                (sub?.Items ?? menu.Items).Add(item);
                refresh.Add(() =>
                {
                    var context = window.CommandContext();
                    item.IsEnabled = command.IsEnabled(context);
                    if (command.MenuTitle != null) item.Text = command.MenuTitle(context);
                    if (command.MenuHidden != null) item.Visibility = command.MenuHidden(context) ? Microsoft.UI.Xaml.Visibility.Collapsed : Microsoft.UI.Xaml.Visibility.Visible;
                    if (item is ToggleMenuFlyoutItem toggle) toggle.IsChecked = command.Checked!(context);
                });
            }
            // a MenuBarItem says nothing when it opens: refresh whenever the state may have changed
            void Refresh()
            {
                if (window.IsClosed) return; // the menu's items are dead with the window
                foreach (var action in refresh) action();
            }
            window.Model.PaneChanged += _ => Refresh();
            window.Model.ActivePaneChanged += _ => Refresh();
            window.Model.LayoutChanged += Refresh;
            window.Model.SelectionChanged += _ => Refresh();
            window.CommandStateChanged += Refresh;
            Refresh();
            bar.Items.Add(menu);
        }
    }
}
