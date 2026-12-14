using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Chrome;

/// <summary>The sidebar: the registered sections as a stock NavigationView's items; the folder the active pane is in is highlighted.</summary>
public static class SidebarBuilder
{
    public static async Task BuildAsync(NavigationView sidebar, WindowContext window)
    {
        // a list per section keeps their order although each answers in its own time
        var sections = window.Registry.SidebarSections.Items;
        var rows = sections.Select(_ => new List<NavigationViewItemBase>()).ToList();

        void Highlight()
        {
            var path = window.Model.ActivePane.Path;
            sidebar.SelectedItem = sidebar.MenuItems.OfType<NavigationViewItem>()
                .FirstOrDefault(item => item.Tag is string folder && PathUtil.Same(folder, path));
        }

        window.Model.PaneChanged += _ => Highlight();
        // Both events, because neither covers everything: NavigationView raises no SelectionChanged for a click on a row that was
        // highlighted before and then cleared, and assistive technology's Select raises no ItemInvoked. The folder the pane is already
        // in is not a navigation (it would drop the pane's selection), so the second of the two does nothing.
        void Go(object? item)
        {
            if (item is NavigationViewItem { Tag: string folder } && !PathUtil.Same(folder, window.Model.ActivePane.Path))
                _ = window.Model.NavigateAsync(window.Model.ActivePane.Id, folder);
        }
        sidebar.ItemInvoked += (sender, args) => Go(args.InvokedItemContainer);
        sidebar.SelectionChanged += (sender, args) => Go(args.SelectedItem);

        await Task.WhenAll(sections.Select(async (section, index) =>
        {
            var items = await section.Items(window);
            if (items.Count == 0) return;
            if (section.Title != null) rows[index].Add(new NavigationViewItemHeader { Content = section.Title });
            foreach (var item in items)
            {
                var icon = new ImageIcon();
                var row = new NavigationViewItem { Content = item.Title, Tag = item.Path, Icon = icon };
                AutomationProperties.SetAutomationId(row, "sidebar:" + item.Path);
                ToolTipService.SetToolTip(row, item.Path);
                rows[index].Add(row);
                _ = LoadIconAsync(window, item.Path, icon);
            }
            sidebar.MenuItems.Clear();
            foreach (var row in rows.SelectMany(r => r)) sidebar.MenuItems.Add(row);
            Highlight();
        }));
    }

    private static async Task LoadIconAsync(WindowContext window, string path, ImageIcon icon) =>
        // a folder that is not there has no icon of its own: the plain folder's then
        icon.Source = await window.Services.Icons.LoadOwnAsync(path) ?? await window.Services.Icons.LoadAsync(path, isDirectory: true);
}
