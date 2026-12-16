using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.ContextMenu;

/// <summary>The right-click menu's own lines, and the commands Properties and Copy as path.</summary>
public sealed class ContextMenuFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        static bool Listed(CommandContext c) => c.Window.Model.Entries(c.PaneId).State == LoadState.Loaded;
        static IReadOnlyList<string> Targets(CommandContext c) => c.Pane.Selection.Count > 0 ? c.Pane.Selection.ToList() : [c.Path];

        app.Commands.Add(new Command("edit.copy-as-path", 4, "Copy as path", c => ContextMenus.CopyPathsAsync(c.Window, Targets(c)))
        {
            Menu = new MenuPlacement("Edit", -1),
            Keys = KeyChord.Parse("ctrl+shift+c"),
            KeysNeedFileFocus = true,
            When = Listed,
        });
        app.Commands.Add(new Command("file.properties", 50, "Properties", c => ContextMenus.PropertiesAsync(c.Window, Targets(c)))
        {
            Menu = new MenuPlacement("File", 6),
            Keys = KeyChord.Parse("alt+enter"),
            KeysNeedFileFocus = true,
            When = Listed,
        });

        void Line(string id, int group, int order, MenuTarget target, string? command,
            Func<ContextMenuContribution, ContextMenuContribution>? with = null)
        {
            var line = new ContextMenuContribution(id, order, group, target) { Command = command };
            app.ContextMenuItems.Add(with?.Invoke(line) ?? line);
        }

        const MenuTarget items = MenuTarget.Items, background = MenuTarget.Background;

        Line("open", ContextMenuGroup.Open, 1, items, "file.open", l => l with { IsDefault = true, Title = "Open\tEnter" });
        Line(MenuLine.OpenWith, ContextMenuGroup.Open, 2, items, null,
            l => l with { Title = "Open with", When = c => ContextMenuRules.ShowsOpenWith(c.Selection) });
        Line("open-in-new-tab", ContextMenuGroup.Open, 3, items, "file.open-in-new-tab",
            l => l with { Title = "Open in new tab\tCtrl+Enter" });
        Line("open-in-new-window", ContextMenuGroup.Open, 4, items, "file.open-in-new-window");

        Line("cut", ContextMenuGroup.Clipboard, 1, items, "edit.cut", l => l with { OnlyWithoutShell = true, Title = "Cut\tCtrl+X" });
        Line("copy", ContextMenuGroup.Clipboard, 2, items, "edit.copy", l => l with { OnlyWithoutShell = true, Title = "Copy\tCtrl+C" });
        Line("delete", ContextMenuGroup.Clipboard, 3, items, "file.delete", l => l with { OnlyWithoutShell = true, Title = "Delete\tDel" });
        Line("rename", ContextMenuGroup.Clipboard, 4, items, "file.rename", l => l with { OnlyWithoutShell = true, Title = "Rename\tF2" });

        Line("view", ContextMenuGroup.View, 1, background, null,
            l => l with { Title = "View", Submenu = _ => ["view.as-icons", "view.as-list", "view.as-gallery"] });
        Line("sort", ContextMenuGroup.View, 2, background, null, l => l with
        {
            Title = "Sort by",
            Submenu = c => c.Window.Registry.Commands.Items.Where(i => i.Id.StartsWith("list.sort.", StringComparison.Ordinal))
                .Select(i => i.Id),
        });
        Line("refresh", ContextMenuGroup.View, 3, background, "view.refresh", l => l with { Title = "Refresh\tF5" });
        Line("paste", ContextMenuGroup.Clipboard, 1, background, "edit.paste",
            l => l with { KeepDisabled = true, Title = "Paste\tCtrl+V" });
        Line("new-folder", ContextMenuGroup.Extras, 1, background, "file.new-folder", l => l with { OnlyWithoutShell = true });
        Line("new-text-file", ContextMenuGroup.Extras, 2, background, "file.new-text-file", l => l with { OnlyWithoutShell = true });
        Line("new-markdown-file", ContextMenuGroup.Extras, 3, background, "file.new-markdown-file",
            l => l with { OnlyWithoutShell = true });

        // New group (order 10), Add to Drop Stack (20) and Set apps (30) go before these two when their features are built
        Line("new-group", ContextMenuGroup.Extras, 10, items, "groups.new");
        Line("add-to-sidebar", ContextMenuGroup.Extras, 40, items, "favorites.add");
        Line("copy-as-path", ContextMenuGroup.Extras, 50, items, "edit.copy-as-path",
            l => l with { Title = "Copy as path\tCtrl+Shift+C" });
        Line("properties", ContextMenuGroup.Extras + 1, 1, items, "file.properties",
            l => l with { OnlyWithoutShell = true, Title = "Properties\tAlt+Enter" });
        Line("folder-properties", ContextMenuGroup.Extras + 1, 2, background, "file.properties",
            l => l with { OnlyWithoutShell = true, Title = "Properties\tAlt+Enter" });

        app.TestStates.Add(new TestStateContribution("contextmenu", 60, ContextMenus.TestState));
        ContextMenus.AddTestCommands(app);
    }
}
