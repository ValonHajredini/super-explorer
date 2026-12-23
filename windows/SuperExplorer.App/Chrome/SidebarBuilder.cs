using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.DragDrop;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;

namespace SuperExplorer.App.Chrome;

/// <summary>
/// The sidebar: each registered section is a collapsible item of a stock NavigationView with its rows under it; the row of the
/// folder the active pane is in is highlighted. What is collapsed is remembered.
/// </summary>
public sealed class SidebarBuilder
{
    private static readonly ConditionalWeakTable<WindowContext, SidebarBuilder> Built = [];
    private const double RowHeight = 24, RowFontSize = 12;

    private readonly NavigationView sidebar;
    private readonly WindowContext window;
    private readonly List<Section> sections;
    private readonly string settingsPath;
    private readonly SidebarSettings settings;

    private sealed class Section(SidebarSectionContribution contribution, NavigationViewItem header)
    {
        public readonly SidebarSectionContribution Contribution = contribution;
        public readonly NavigationViewItem Header = header;
        public IReadOnlyList<SidebarItem> Items = [];
        public string? Signature;
        public int Ticket;
    }

    private SidebarBuilder(NavigationView sidebar, WindowContext window)
    {
        this.sidebar = sidebar;
        this.window = window;
        settingsPath = SettingsText.PathFor(window.Services.Environment.UserData, "sidebar");
        settings = SidebarSettings.FromJson(SettingsText.Read(settingsPath));
        sections = window.Registry.SidebarSections.Items.Select(MakeSection).ToList();
    }

    public static Task BuildAsync(NavigationView sidebar, WindowContext window)
    {
        var builder = new SidebarBuilder(sidebar, window);
        Built.AddOrUpdate(window, builder);
        return builder.StartAsync();
    }

    /// <summary>What the sidebar of this window shows, for the test driver.</summary>
    public static object? Describe(WindowContext window) => !Built.TryGetValue(window, out var builder) ? null : new
    {
        selected = (builder.sidebar.SelectedItem as NavigationViewItem)?.Tag is SidebarItem current ? current.Path : null,
        sections = builder.sections.Where(s => builder.sidebar.MenuItems.Contains(s.Header)).Select(s => new
        {
            id = s.Contribution.Id,
            title = s.Contribution.Title,
            expanded = s.Header.IsExpanded,
            rows = s.Items.Select(i => new { path = i.Path, title = i.Title, dimmed = i.IsDimmed, button = i.Button?.Id }).ToList(),
        }).ToList(),
    };

    private Section MakeSection(SidebarSectionContribution contribution)
    {
        var header = new NavigationViewItem
        {
            Content = contribution.Title ?? "", SelectsOnInvoked = false, IsExpanded = !settings.IsCollapsed(contribution.Id),
            MinHeight = RowHeight, FontSize = RowFontSize, Margin = new Thickness(0, 6, 0, 0),
        };
        AutomationProperties.SetAutomationId(header, "sidebar.section:" + contribution.Id);
        var section = new Section(contribution, header);
        header.RegisterPropertyChangedCallback(NavigationViewItem.IsExpandedProperty, (_, _) =>
        {
            if (settings.Set(contribution.Id, !header.IsExpanded)) SettingsText.Write(settingsPath, settings.ToJson());
            Highlight();
        });
        TakeDrops(header, section, () => 0);
        return section;
    }

    private async Task StartAsync()
    {
        window.Model.PaneChanged += _ => Highlight();
        window.Model.ActivePaneChanged += _ => Highlight();
        // Both events, because neither covers everything: NavigationView raises no SelectionChanged for a click on a row that was
        // highlighted before and then cleared, and assistive technology's Select raises no ItemInvoked. The folder the pane is already
        // in is not a navigation (it would drop the pane's selection), so the second of the two does nothing.
        sidebar.ItemInvoked += (_, args) => Go(args.InvokedItemContainer);
        sidebar.SelectionChanged += (_, args) => Go(args.SelectedItem);
        if (window.Registry.SidebarHeaders.Items.Count > 0)
        {
            var header = new StackPanel();
            foreach (var item in window.Registry.SidebarHeaders.Items) header.Children.Add(item.Create(window));
            sidebar.PaneHeader = header;
        }
        if (window.Registry.SidebarFooters.Items.Count > 0)
        {
            var footer = new StackPanel();
            foreach (var item in window.Registry.SidebarFooters.Items) footer.Children.Add(item.Create(window));
            sidebar.PaneFooter = footer;
        }
        foreach (var section in sections) section.Contribution.Watch?.Invoke(window, () => _ = LoadAsync(section));
        // Settings ▸ Sidebar switches sections on and off: show them again with what they hold
        void PreferencesChanged(AppPreferences old, AppPreferences now)
        {
            if (old.HiddenSections.SequenceEqual(now.HiddenSections)) return;
            foreach (var section in sections)
            {
                section.Signature = null;
                _ = LoadAsync(section);
            }
        }
        window.Services.Preferences.Changed += PreferencesChanged;
        window.WhenClosed(() => window.Services.Preferences.Changed -= PreferencesChanged);
        await Task.WhenAll(sections.Select(LoadAsync));
    }

    private void Go(object? invoked)
    {
        if (invoked is not NavigationViewItem { Tag: SidebarItem item }) return;
        if (item.Activate is { } activate) _ = activate();
        else if (!PathUtil.Same(item.Path, window.Model.ActivePane.Path))
            _ = window.Model.NavigateAsync(window.Model.ActivePane.Id, item.Path);
    }

    private void Highlight()
    {
        var path = window.Model.ActivePane.Path;
        // never a greyed row (selecting it would run it), never one inside a collapsed section
        sidebar.SelectedItem = sections.Where(s => s.Header.IsExpanded)
            .SelectMany(s => s.Header.MenuItems.OfType<NavigationViewItem>())
            .FirstOrDefault(row => row.Tag is SidebarItem { IsDimmed: false } item
                && (item.IsCurrent || (item.Activate == null && PathUtil.Same(item.Path, path))));
    }

    private bool IsOff(Section section) => section.Contribution.IsOff?.Invoke(window.Services) == true;

    private async Task LoadAsync(Section section)
    {
        var ticket = ++section.Ticket;
        var items = await section.Contribution.Items(window);
        if (ticket != section.Ticket) return; // a newer answer is on its way
        var signature = string.Join('\n', items.Select(i =>
            $"{i.Path}|{i.Title}|{i.Glyph}|{i.IsDimmed}|{i.TintRgb}|{i.Hollow}|{i.IsCurrent}|{i.Button?.Id}|{string.Join(',', i.Menu.Select(m => m.Id))}"));
        section.Items = items;
        if (signature == section.Signature) return;
        section.Signature = signature;
        var shown = sidebar.MenuItems.Contains(section.Header);
        var wanted = (items.Count > 0 || section.Contribution.KeepWhenEmpty) && !IsOff(section);
        section.Header.MenuItems.Clear();
        for (var i = 0; i < items.Count; i++) section.Header.MenuItems.Add(MakeRow(section, items[i], i));
        if (!wanted) sidebar.MenuItems.Remove(section.Header);
        else if (!shown)
        {
            var before = sections.TakeWhile(s => s != section).Count(s => sidebar.MenuItems.Contains(s.Header));
            sidebar.MenuItems.Insert(before, section.Header);
        }
        Highlight();
    }

    private NavigationViewItem MakeRow(Section section, SidebarItem item, int index)
    {
        var icon = new ImageIcon();
        var dot = item.TintRgb is { } rgb
            ? new FontIcon
            {
                Glyph = "\uEA3B", FontSize = 12,
                Foreground = new SolidColorBrush(Windows.UI.Color.FromArgb(255, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb)),
            }
            : item.Hollow ? new FontIcon { Glyph = "\uEA3A", FontSize = 12 }
            : item.Glyph is { } glyph ? new FontIcon { Glyph = glyph } : null;
        var row = new NavigationViewItem
        {
            Content = Content(item), Tag = item, Icon = (IconElement?)dot ?? icon, Opacity = item.IsDimmed ? 0.45 : 1, SelectsOnInvoked = !item.IsDimmed,
            MinHeight = RowHeight, FontSize = RowFontSize,
        };
        AutomationProperties.SetAutomationId(row, "sidebar:" + item.Path);
        AutomationProperties.SetName(row, item.Title);
        ToolTipService.SetToolTip(row, item.ToolTip ?? item.Path);
        var extra = Features.ContextMenu.ContextMenus.SidebarLines(window, item);
        var lines = OpenElsewhere(item).Concat(item.Menu).Concat(extra).ToList();
        if (lines.Count > 0)
        {
            var menu = new MenuFlyout();
            foreach (var action in lines)
            {
                if (menu.Items.Count > 0 && ((item.Menu.Count > 0 && ReferenceEquals(action, item.Menu[0]))
                    || (extra.Count > 0 && ReferenceEquals(action, extra[0]))))
                    menu.Items.Add(new MenuFlyoutSeparator());
                var line = new MenuFlyoutItem { Text = action.Title };
                AutomationProperties.SetAutomationId(line, "sidebar.menu:" + action.Id);
                line.Click += (_, _) => _ = action.Run();
                menu.Items.Add(line);
            }
            row.ContextFlyout = menu;
        }
        if (section.Contribution.DragFormat is { } format) MakeDraggable(row, format, item.Path);
        TakeDrops(row, section, () => index);
        if (dot == null) _ = LoadIconAsync(item.Path, icon);
        return row;
    }

    /// <summary>A row that goes to a folder can also open it in a tab or window of its own, as the File menu does for a folder.</summary>
    private IEnumerable<SidebarAction> OpenElsewhere(SidebarItem item)
    {
        if (window.Host is not { } host || item.IsDimmed || item.Activate != null) yield break;
        yield return new SidebarAction("open-terminal", "Open terminal here",
            () => Features.Terminal.TerminalFeature.Open(window, item.Path, window.Model.ActivePane.Id, newPane: false));
        yield return new SidebarAction("open-in-new-tab", "Open in new tab", () =>
        {
            host.OpenTab(item.Path, window);
            return Task.CompletedTask;
        });
        yield return new SidebarAction("open-in-new-window", "Open in new window", () =>
        {
            host.Manager.OpenWindow(item.Path, window);
            return Task.CompletedTask;
        });
    }

    // CanDrag does nothing on a NavigationViewItem (it captures the pointer), so the drag is started by hand
    private static void MakeDraggable(NavigationViewItem row, string format, string path)
    {
        Windows.Foundation.Point? pressed = null;
        row.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, args) =>
        {
            var point = args.GetCurrentPoint(row);
            pressed = point.Properties.IsLeftButtonPressed ? point.Position : null;
        }), handledEventsToo: true);
        row.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler(async (_, args) =>
        {
            if (pressed is not { } from) return;
            var point = args.GetCurrentPoint(row);
            if (!point.Properties.IsLeftButtonPressed) pressed = null;
            else if (Math.Abs(point.Position.X - from.X) > 6 || Math.Abs(point.Position.Y - from.Y) > 6)
            {
                pressed = null;
                try { await row.StartDragAsync(point); }
                catch (System.Runtime.InteropServices.COMException) { } // a drag is already going on
            }
        }), handledEventsToo: true);
        row.DragStarting += (_, args) =>
        {
            args.Data.SetData(format, path);
            args.Data.RequestedOperation = DataPackageOperation.Move;
        };
    }

    private static object Content(SidebarItem item)
    {
        if (item.Button is not { } action) return item.Title;
        var panel = new Grid { ColumnSpacing = 4 };
        panel.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        panel.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        panel.Children.Add(new TextBlock
        {
            Text = item.Title, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
        });
        var button = new Button
        {
            // drawn in the text's colour, not as a colour emoji
            Content = new TextBlock { Text = action.Glyph ?? action.Title, IsColorFontEnabled = false }, Padding = new Thickness(6, 0, 6, 2), MinWidth = 0, MinHeight = 0,
            BorderThickness = new Thickness(0), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        AutomationProperties.SetAutomationId(button, $"sidebar.{action.Id}:{item.Path}");
        AutomationProperties.SetName(button, action.Title);
        ToolTipService.SetToolTip(button, action.Title);
        button.Click += (_, _) => _ = action.Run();
        Grid.SetColumn(button, 1);
        panel.Children.Add(button);
        return panel;
    }

    private void TakeDrops(NavigationViewItem target, Section section, Func<int> index)
    {
        // Files dropped on the middle of a row that goes to a folder go into that folder (as in Explorer's navigation pane); the
        // edges of a row, and a section's header, are where a drop pins or reorders (the section's own drop).
        var folder = target.Tag is SidebarItem { IsDimmed: false, Activate: null } row ? row.Path : null;
        var pins = section.Contribution is { Drop: not null, CanDrop: not null };
        if (!pins && folder == null) return;
        target.AllowDrop = true;
        DropSite? Into(DragEventArgs args)
        {
            if (folder == null || !Features.DragDrop.DropTargets.CarriesFiles(args.DataView)) return null;
            if (section.Contribution.DragFormat is { } own && args.DataView.Contains(own)) return null; // a row being moved
            var y = args.GetPosition(target).Y / Math.Max(1, target.ActualHeight);
            if (pins && (y < 0.25 || y > 0.75)) return null;
            var pane = window.Model.ActivePane.Id;
            return new DropSite(pane, folder, "sidebar:" + folder, target,
                () => _ = window.Model.NavigateAsync(window.Model.ActivePane.Id, folder));
        }
        target.DragOver += async (_, args) =>
        {
            if (Into(args) is { } site)
            {
                await Features.DragDrop.DropTargets.OverAsync(window, args, _ => site, dropping: false);
                return;
            }
            if (!pins) return;
            Features.DragDrop.DropService.For(window).DragEnded();
            Pin(section, args);
        };
        target.DragLeave += (_, _) => Features.DragDrop.DropService.For(window).DragEnded();
        target.Drop += async (_, args) =>
        {
            if (Into(args) is { } site)
            {
                await Features.DragDrop.DropTargets.OverAsync(window, args, _ => site, dropping: true);
                return;
            }
            if (section.Contribution is not { Drop: { } drop, CanDrop: { } can }) return;
            args.Handled = true;
            if (!can(args.DataView)) return;
            // below the middle of a row means after it
            var after = !ReferenceEquals(target, section.Header) && args.GetPosition(target).Y > target.ActualHeight / 2;
            var deferral = args.GetDeferral();
            try { await drop(window, args.DataView, index() + (after ? 1 : 0)); }
            finally { deferral.Complete(); }
        };
    }

    private static void Pin(Section section, DragEventArgs args)
    {
        if (section.Contribution is not { CanDrop: { } can }) return;
        args.Handled = true;
        if (!can(args.DataView))
        {
            args.AcceptedOperation = DataPackageOperation.None;
            return;
        }
        var own = section.Contribution.DragFormat is { } format && args.DataView.Contains(format);
        // never "move" for what comes from elsewhere: its source would delete the files
        args.AcceptedOperation = own ? DataPackageOperation.Move
            : args.AllowedOperations.HasFlag(DataPackageOperation.Link) ? DataPackageOperation.Link : DataPackageOperation.Copy;
        args.DragUIOverride.Caption = own ? "Move here" : "Add to Sidebar";
    }

    // a folder that is not there has no icon of its own: the plain folder's then
    private async Task LoadIconAsync(string path, ImageIcon icon) =>
        icon.Source = await window.Services.Icons.LoadOwnAsync(path) ?? await window.Services.Icons.LoadAsync(path, isDirectory: true);
}
