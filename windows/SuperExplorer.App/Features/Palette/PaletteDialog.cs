using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.Tabs;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.System;

namespace SuperExplorer.App.Features.Palette;

/// <summary>
/// The palette's dialog: a search box over the rows (commands, folders, tabs). Up / Down move, Enter runs, Esc closes. While it is
/// up no command acts on the window behind it (<see cref="WindowContext.ModalOpen"/>); the chosen row runs after it has closed, in
/// the context of the pane it was opened from. What can run is read when it opens.
/// </summary>
internal sealed class PaletteDialog
{
    public static PaletteDialog? Current { get; private set; }

    private readonly WindowContext window;
    private readonly PaneId paneId;
    private readonly PaletteStore store;
    private readonly IReadOnlyList<PaletteCommand> commands;
    private readonly IReadOnlyList<PaletteFolder> folders;
    private readonly IReadOnlyList<PaletteTab> tabs;
    private readonly Dictionary<string, (TabWindow Host, BrowserTab Tab)> tabTargets;
    private readonly string currentPath;

    private readonly TextBox field = new() { PlaceholderText = "Type a command, folder or tab" };
    private readonly StackPanel list = new() { Spacing = 0 };
    private readonly ScrollViewer scroller;
    private readonly List<(PaletteRow Row, Button Button)> shown = [];
    private IReadOnlyList<PaletteSection> sections = [];
    private int selected;
    private ContentDialog? dialog;
    private PaletteRow? chosen;

    private PaletteDialog(
        WindowContext window, PaneId paneId, IReadOnlyList<PaletteCommand> commands, IReadOnlyList<PaletteFolder> folders,
        IReadOnlyList<PaletteTab> tabs, Dictionary<string, (TabWindow, BrowserTab)> tabTargets)
    {
        this.window = window;
        this.paneId = paneId;
        store = PaletteStore.For(window.Services);
        this.commands = commands;
        this.folders = folders;
        this.tabs = tabs;
        this.tabTargets = tabTargets;
        currentPath = window.Model.State.Pane(paneId)?.Path ?? "";
        scroller = new ScrollViewer { Content = list, MaxHeight = 380, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    public WindowContext Window => window;

    // MARK: opening

    public static async Task ShowAsync(WindowContext window, PaneId paneId)
    {
        // asked for the moment the window is made (a key at launch): the content may not be in the tree yet
        for (var wait = 0; wait < 30 && window.Root?.XamlRoot == null && !window.IsClosed; wait++) await Task.Delay(100);
        if (Current != null || window.ModalOpen || window.Root?.XamlRoot is not { } xamlRoot)
        {
            window.Services.Log.Write($"palette: not opened (current {Current != null}, modal {window.ModalOpen})");
            return;
        }
        var store = PaletteStore.For(window.Services);
        var context = window.CommandContext(paneId);

        // what can run now: the menu bar's lines that are enabled, with the title the menu shows
        var commands = new List<PaletteCommand>();
        foreach (var command in window.Registry.Commands.Items)
        {
            if (command.Menu == null || command.Id == PaletteFeature.CommandId) continue;
            if (command.MenuHidden?.Invoke(context) == true || !command.IsEnabled(context)) continue;
            var menu = command.Menu.Menu + (command.Menu.Submenu is { } sub ? " > " + sub : "");
            commands.Add(new PaletteCommand(command.Id, command.MenuTitle?.Invoke(context) ?? command.Title, menu,
                command.Keys?.ToString() ?? "", command.Checked?.Invoke(context) == true));
        }

        // folders that are gone are forgotten (looked at off the UI thread; a dead share does not hold the palette up)
        var remembered = store.Recents.Folders.ToList();
        var check = Task.Run(() => remembered.Where(f => !Directory.Exists(PathUtil.ForApi(f))).ToList());
        if (await Task.WhenAny(check, Task.Delay(1500)) == check) store.Forget(await check);
        else _ = check.ContinueWith(t => window.Root?.DispatcherQueue.TryEnqueue(() => store.Forget(t.Result)), TaskContinuationOptions.OnlyOnRanToCompletion);

        var favorites = await PaletteFeature.FavoritesAsync(window);
        if (Current != null || window.IsClosed || window.Root?.XamlRoot == null)
        {
            window.Services.Log.Write("palette: gone while it was being made ready");
            return;
        }
        var home = window.Services.Environment.Home;
        var folders = PaletteModel.Folders(favorites, store.Recents.Folders, home);

        var tabList = new List<PaletteTab>();
        var targets = new Dictionary<string, (TabWindow, BrowserTab)>();
        var manager = window.Host?.Manager;
        var windows = manager?.Windows.ToList() ?? [];
        for (var w = 0; w < windows.Count; w++)
        {
            var tabsOfWindow = windows[w].Tabs;
            for (var t = 0; t < tabsOfWindow.Count; t++)
            {
                var tab = tabsOfWindow[t];
                var path = tab.Context.Model.ActivePane.Path;
                var id = $"tab:{w + 1}.{t + 1}";
                targets[id] = (windows[w], tab);
                tabList.Add(new PaletteTab(id, PathUtil.Name(path), PaletteModel.DisplayPath(path, home), ReferenceEquals(tab.Context, window)));
            }
        }

        var palette = new PaletteDialog(window, paneId, commands, folders, tabList, targets);
        Current = palette;
        store.Opened++;
        try { await palette.RunAsync(xamlRoot); }
        finally { Current = null; }
        if (palette.chosen is { } row) await palette.RunChosenAsync(row);
    }

    private async Task RunAsync(XamlRoot xamlRoot)
    {
        field.PlaceholderText = "Type a command, folder or tab";
        AutomationProperties.SetAutomationId(field, "palette.field");
        AutomationProperties.SetName(field, "Command palette search");
        AutomationProperties.SetAutomationId(list, "palette.list");
        AutomationProperties.SetName(list, "Results");
        field.TextChanged += (_, _) => Refresh();
        field.PreviewKeyDown += OnKey;

        var content = new StackPanel { Spacing = 8, Width = 560 };
        content.Children.Add(field);
        content.Children.Add(scroller);

        dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root!.ActualTheme, Content = content, Padding = new Thickness(0),
        };
        dialog.Resources["ContentDialogMaxWidth"] = 640.0;
        dialog.Resources["ContentDialogPadding"] = new Thickness(16);
        AutomationProperties.SetAutomationId(dialog, "dialog");
        AutomationProperties.SetName(dialog, "Command palette");
        dialog.Opened += (_, _) => field.Focus(FocusState.Programmatic);
        Refresh();

        SetModal(true);
        try { await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException e) { window.Services.Log.Write("palette: " + e.Message); } // another dialog is already up
        finally { SetModal(false); }
    }

    private void SetModal(bool on)
    {
        // every tab of the window sits behind the dialog
        foreach (var tab in window.Host?.Tabs ?? [])
            tab.Context.ModalOpen = on;
        window.ModalOpen = on;
    }

    // MARK: the list

    private void Refresh()
    {
        sections = PaletteModel.Sections(new PaletteModel.Input(
            field.Text, commands, folders, tabs, store.Recents.Commands, store.Recents.Folders, currentPath));
        list.Children.Clear();
        shown.Clear();
        foreach (var section in sections)
        {
            list.Children.Add(Header(section.Kind));
            foreach (var row in section.Rows)
            {
                var button = RowButton(row, shown.Count);
                shown.Add((row, button));
                list.Children.Add(button);
            }
        }
        if (shown.Count == 0)
        {
            var empty = new TextBlock
            {
                Text = field.Text.Trim().Length == 0 ? "Start typing to find a command, a folder or a tab" : "Nothing matches",
                Margin = new Thickness(8, 12, 8, 12), Foreground = Secondary(),
            };
            AutomationProperties.SetAutomationId(empty, "palette.empty");
            list.Children.Add(empty);
        }
        Select(0);
    }

    private void Select(int index)
    {
        selected = shown.Count == 0 ? 0 : Math.Clamp(index, 0, shown.Count - 1);
        for (var i = 0; i < shown.Count; i++)
            shown[i].Button.Background = i == selected
                ? (Brush)Application.Current.Resources["SubtleFillColorSecondaryBrush"]
                : new SolidColorBrush(Colors.Transparent);
        if (shown.Count > 0) shown[selected].Button.StartBringIntoView();
    }

    private void OnKey(object sender, Microsoft.UI.Xaml.Input.KeyRoutedEventArgs args)
    {
        switch (args.Key)
        {
            case VirtualKey.Down: Select(selected + 1); args.Handled = true; break;
            case VirtualKey.Up: Select(selected - 1); args.Handled = true; break;
            case VirtualKey.Enter when shown.Count > 0: Accept(shown[selected].Row); args.Handled = true; break;
            case VirtualKey.Escape: dialog?.Hide(); args.Handled = true; break;
        }
    }

    private void Accept(PaletteRow row)
    {
        chosen = row;
        dialog?.Hide();
    }

    private static string Title(PaletteSectionKind kind) => kind switch
    {
        PaletteSectionKind.RecentCommands => "Recent commands",
        PaletteSectionKind.RecentFolders => "Recent folders",
        PaletteSectionKind.Commands => "Commands",
        PaletteSectionKind.Folders => "Folders",
        _ => "Tabs",
    };

    private static string TagText(PaletteTag tag) => tag switch
    {
        PaletteTag.Favorite => "Favorite",
        PaletteTag.Recent => "Recent",
        PaletteTag.Current => "Current tab",
        PaletteTag.Tab => "Tab",
        _ => "",
    };

    private static Brush Secondary() => (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];

    private static TextBlock Header(PaletteSectionKind kind)
    {
        var text = new TextBlock { Text = Title(kind), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = Secondary(), Margin = new Thickness(8, 8, 8, 2) };
        AutomationProperties.SetAutomationId(text, "palette.section:" + kind.ToString().ToLowerInvariant());
        return text;
    }

    private Button RowButton(PaletteRow row, int index)
    {
        var grid = new Grid { ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var left = new StackPanel();
        left.Children.Add(Marked(row.Title, row.TitleMarks, 14, null));
        if (row.Hint.Length > 0) left.Children.Add(Marked(row.Hint, row.HintMarks, 12, Secondary()));
        grid.Children.Add(left);
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        if (row.IsChecked) right.Children.Add(new FontIcon { Glyph = "", FontSize = 12 });
        var side = row.Shortcut.Length > 0 ? row.Shortcut : TagText(row.Tag);
        if (side.Length > 0) right.Children.Add(new TextBlock { Text = side, FontSize = 12, Foreground = Secondary() });
        Grid.SetColumn(right, 1);
        grid.Children.Add(right);

        var button = new Button
        {
            Content = grid, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(8, 5, 8, 5), BorderThickness = new Thickness(0), IsTabStop = false,
            Background = new SolidColorBrush(Colors.Transparent), CornerRadius = new CornerRadius(4),
        };
        AutomationProperties.SetAutomationId(button, "palette.row:" + row.Id);
        AutomationProperties.SetName(button, row.Title + (row.Hint.Length > 0 ? ", " + row.Hint : "") + (side.Length > 0 ? ", " + side : ""));
        button.Click += (_, _) => Accept(row);
        button.PointerEntered += (_, _) => Select(index);
        return button;
    }

    /// <summary>The text with the letters that matched in bold.</summary>
    private static TextBlock Marked(string text, IReadOnlyList<int> marks, double size, Brush? foreground)
    {
        var block = new TextBlock { FontSize = size, TextTrimming = TextTrimming.CharacterEllipsis };
        if (foreground != null) block.Foreground = foreground;
        var at = 0;
        foreach (var range in FuzzyMatch.Ranges(text, marks))
        {
            if (range.Start > at) block.Inlines.Add(new Run { Text = text[at..range.Start] });
            block.Inlines.Add(new Run { Text = text.Substring(range.Start, range.Length), FontWeight = FontWeights.Bold });
            at = range.End;
        }
        if (at < text.Length) block.Inlines.Add(new Run { Text = text[at..] });
        return block;
    }

    // MARK: running

    /// <summary>After the palette has closed: the command runs in the pane it was opened from, the folder is opened there, the tab comes forward.</summary>
    private async Task RunChosenAsync(PaletteRow row)
    {
        switch (row.Kind)
        {
            case PaletteRowKind.Command:
                if (window.IsClosed || window.Registry.Commands[row.Id] is not { } command) return;
                var pane = window.Model.State.Pane(paneId) != null ? paneId : window.Model.ActivePane.Id;
                var context = window.CommandContext(pane);
                if (!command.IsEnabled(context)) return;
                store.NoteCommand(row.Id);
                await command.Run(context);
                break;
            case PaletteRowKind.Folder:
                if (window.IsClosed) return;
                var there = await Task.Run(() => Directory.Exists(PathUtil.ForApi(row.Id)));
                if (!there)
                {
                    store.Forget([row.Id]);
                    await window.TellAsync("Command palette", $"“{PathUtil.Name(row.Id)}” no longer exists.");
                    return;
                }
                store.NoteFolderRun(row.Id);
                await window.Model.NavigateAsync(window.Model.State.Pane(paneId) != null ? paneId : window.Model.ActivePane.Id, row.Id);
                window.FocusActivePane?.Invoke();
                break;
            case PaletteRowKind.Tab:
                if (!tabTargets.TryGetValue(row.Id, out var target) || !target.Host.Tabs.Contains(target.Tab)) return;
                store.NoteTabRun(row.Id);
                target.Host.ShowTab(target.Tab);
                break;
        }
    }

    // MARK: test state

    public object Describe() => new
    {
        query = field.Text,
        focused = field.FocusState != FocusState.Unfocused,
        selected = shown.Count > selected ? shown[selected].Row.Id : null,
        sections = sections.Select(s => new
        {
            kind = s.Kind.ToString(),
            rows = s.Rows.Select(r => new
            {
                kind = r.Kind.ToString().ToLowerInvariant(), id = r.Id, title = r.Title, hint = r.Hint, shortcut = r.Shortcut,
                tag = r.Tag.ToString().ToLowerInvariant(), @checked = r.IsChecked, marks = r.TitleMarks,
            }).ToList(),
        }).ToList(),
    };
}
