using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Launcher;

/// <summary>
/// "Set apps for this folder…": a dialog that edits a <see cref="LauncherDraft"/> — "Same as &lt;ancestor&gt;" or "Custom apps for this
/// folder", the list of apps and commands (when each shows, which Alt key it has, move up / down, remove), Add app… (the file picker),
/// Add command…, "Use in all subfolders", Save / Cancel. Nothing is written before Save; Save refuses a blank pattern and a bad command
/// and says why. The rules of the draft are Core's (<see cref="LauncherDraft"/>).
/// </summary>
internal sealed class LauncherSetupDialog
{
    /// <summary>What a test reads of the dialog that is open (null = none).</summary>
    public static LauncherSetupDialog? Current { get; private set; }

    private readonly WindowContext window;
    private readonly LauncherStore store;
    private readonly string folder;
    private readonly LauncherResolved inherited;
    private LauncherDraft draft;
    private readonly bool hadOwnSet;
    private readonly StackPanel rows = new() { Spacing = 4 };
    private readonly TextBlock origin = new() { TextWrapping = TextWrapping.WrapWholeWords, Foreground = Secondary() };
    private readonly RadioButton same = new() { GroupName = "launcher-source" };
    private readonly RadioButton custom = new() { GroupName = "launcher-source", Content = "Custom apps for this folder" };
    private readonly Button reset = new() { Content = "Reset to inherited" };
    private readonly CheckBox inheritBox = new();
    private readonly TextBlock problem = new() { TextWrapping = TextWrapping.WrapWholeWords, Foreground = new SolidColorBrush(Microsoft.UI.Colors.IndianRed), Visibility = Visibility.Collapsed };
    private readonly StackPanel commandEditor = new() { Orientation = Orientation.Horizontal, Spacing = 6, Visibility = Visibility.Collapsed };
    private readonly TextBox commandLabel = new() { PlaceholderText = "Name (optional)", Width = 140 };
    private readonly TextBox commandText = new() { PlaceholderText = "Command, e.g. npm run dev", Width = 260 };
    private bool building;

    private static Brush Secondary() => (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];

    private LauncherSetupDialog(WindowContext window, string folder)
    {
        this.window = window;
        this.folder = PathUtil.Normalize(folder);
        store = LauncherStore.For(window.Services);
        var (initial, from) = LauncherDraft.Initial(this.folder, store.Settings.Sets, store.DefaultItems, store.Home);
        draft = initial;
        inherited = from;
        hadOwnSet = initial.Source == LauncherDraft.SourceKind.Custom;
    }

    public string Folder => folder;
    public LauncherDraft Draft => draft;
    public string? Problem => problem.Visibility == Visibility.Visible ? problem.Text : null;

    /// <summary>Opens the dialog for <paramref name="folder"/>; <paramref name="addAppFirst"/> starts with the file picker. Returns when it is closed.</summary>
    public static async Task ShowAsync(WindowContext window, string folder, bool addAppFirst = false)
    {
        if (Current != null || window.Root?.XamlRoot is not { } xamlRoot) return;
        var sheet = new LauncherSetupDialog(window, folder);
        Current = sheet;
        try { await sheet.RunAsync(xamlRoot, addAppFirst); }
        finally { Current = null; }
    }

    private async Task RunAsync(XamlRoot xamlRoot, bool addAppFirst)
    {
        var name = PathUtil.Name(folder);
        same.Content = $"Same as {PathUtil.Name(inherited.Folder)} ({Summary(inherited.Items)})";
        Ident(same, "launcher.source.same", "Same as the folder it inherits from");
        Ident(custom, "launcher.source.custom", "Custom apps for this folder");
        Ident(reset, "launcher.reset", "Reset to inherited");
        Ident(inheritBox, "launcher.inherit", $"Use in all subfolders of {name}");
        Ident(problem, "launcher.sheet.problem", "Problem");
        Ident(origin, "launcher.sheet.origin", "Where the set comes from");
        inheritBox.Content = $"Use in all subfolders of {name}";
        origin.Text = LauncherOrigin.Label(folder, store.Resolve(folder)).Text;

        same.Checked += (_, _) => { if (!building) { Choose(LauncherDraft.SourceKind.Inherit); } };
        custom.Checked += (_, _) => { if (!building) { Choose(LauncherDraft.SourceKind.Custom); } };
        reset.Click += (_, _) => Choose(LauncherDraft.SourceKind.Inherit);
        inheritBox.Checked += (_, _) => { if (!building) Edit(draft with { Inherit = true }); };
        inheritBox.Unchecked += (_, _) => { if (!building) Edit(draft with { Inherit = false }); };

        var addApp = new Button { Content = "Add app…" };
        Ident(addApp, "launcher.add-app", "Add app");
        addApp.Click += async (_, _) => await AddAppAsync();
        var addCommand = new Button { Content = "Add command…" };
        Ident(addCommand, "launcher.add-command", "Add command");
        addCommand.Click += (_, _) =>
        {
            commandEditor.Visibility = Visibility.Visible;
            commandText.Focus(FocusState.Programmatic);
        };
        var commit = new Button { Content = "Add" };
        Ident(commit, "launcher.command.commit", "Add this command");
        Ident(commandLabel, "launcher.command.label", "Command name");
        Ident(commandText, "launcher.command.text", "Command");
        commit.Click += (_, _) => AddCommand();
        commandText.KeyDown += (_, args) =>
        {
            if (args.Key != Windows.System.VirtualKey.Enter) return;
            args.Handled = true;
            AddCommand();
        };
        commandEditor.Children.Add(commandLabel);
        commandEditor.Children.Add(commandText);
        commandEditor.Children.Add(commit);

        var content = new StackPanel { Spacing = 10, Width = 560 };
        content.Children.Add(origin);
        content.Children.Add(same);
        content.Children.Add(custom);
        content.Children.Add(reset);
        content.Children.Add(rows);
        content.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { addApp, addCommand } });
        content.Children.Add(commandEditor);
        content.Children.Add(inheritBox);
        content.Children.Add(problem);

        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root!.ActualTheme, Title = $"Apps for “{name}”",
            Content = new ScrollViewer { Content = content, MaxHeight = 520, VerticalScrollBarVisibility = ScrollBarVisibility.Auto },
            PrimaryButtonText = "Save", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary,
        };
        AutomationProperties.SetAutomationId(dialog, "dialog");
        dialog.PrimaryButtonClick += (_, args) =>
        {
            if (Check() is { } why)
            {
                args.Cancel = true; // the sheet stays up with the reason under the list
                Say(why);
                return;
            }
            store.Apply(draft, folder);
        };
        Render();
        if (addAppFirst) _ = window.Root.DispatcherQueue.TryEnqueue(async () => await AddAppAsync());
        try { await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException) { } // another dialog is already up
    }

    private static string Summary(IReadOnlyList<LauncherItem> items) =>
        items.Count == 0 ? "no apps" : string.Join(", ", items.Take(4).Select(LauncherApps.NameOf)) + (items.Count > 4 ? "…" : "");

    private static void Ident(DependencyObject element, string id, string name)
    {
        AutomationProperties.SetAutomationId(element, id);
        AutomationProperties.SetName(element, name);
    }

    private void Say(string? text)
    {
        problem.Text = text ?? "";
        problem.Visibility = text == null ? Visibility.Collapsed : Visibility.Visible;
    }

    /// <summary>The reason Save is refused, or null.</summary>
    private string? Check()
    {
        if (draft.BlankPatternItem is { } blank)
            return $"Type a pattern for “{LauncherApps.NameOf(blank)}”, or choose Always.";
        if (draft.BadCommand is { } bad) return LauncherCommand.Message(bad.Problem);
        return null;
    }

    private void Choose(LauncherDraft.SourceKind source)
    {
        draft = draft with { Source = source };
        if (source == LauncherDraft.SourceKind.Inherit) draft = draft with { Items = inherited.Items.Select(i => i.Cloned()).ToList(), Inherit = true };
        Say(null);
        Render();
    }

    /// <summary>An edit of the list or the box: editing while "Same as …" is on flips to Custom, on a copy.</summary>
    private void Edit(LauncherDraft next, bool render = true)
    {
        draft = next with { Source = LauncherDraft.SourceKind.Custom };
        Say(null);
        if (render) Render();
        else SyncRadios();
    }

    private void SyncRadios()
    {
        building = true;
        same.IsChecked = draft.Source == LauncherDraft.SourceKind.Inherit;
        custom.IsChecked = draft.Source == LauncherDraft.SourceKind.Custom;
        reset.Visibility = hadOwnSet || draft.Source == LauncherDraft.SourceKind.Custom ? Visibility.Visible : Visibility.Collapsed;
        inheritBox.IsChecked = draft.Inherit;
        inheritBox.IsEnabled = draft.Source == LauncherDraft.SourceKind.Custom;
        building = false;
    }

    private async Task AddAppAsync()
    {
        var path = await Pick.AppAsync(window);
        if (path == null) return;
        var id = LauncherDefaults.CandidateForProgram(path)?.Id;
        var item = LauncherItem.App(path, id, LauncherDefaults.SuggestedFit(path));
        Edit(draft with { Items = draft.Items.Append(item).ToList() });
    }

    private void AddCommand()
    {
        if (LauncherCommand.ProblemWith(commandText.Text) is { } why)
        {
            Say(LauncherCommand.Message(why));
            return;
        }
        var item = LauncherItem.Command(commandText.Text.Trim(), commandLabel.Text.Trim());
        commandLabel.Text = commandText.Text = "";
        commandEditor.Visibility = Visibility.Collapsed;
        Edit(draft with { Items = draft.Items.Append(item).ToList() });
    }

    private void Render()
    {
        SyncRadios();
        rows.Children.Clear();
        var items = draft.Items;
        for (var i = 0; i < items.Count; i++) rows.Children.Add(Row(items[i], i, items.Count));
        if (items.Count == 0)
            rows.Children.Add(new TextBlock { Text = "No apps. Add one below.", Foreground = Secondary() });
    }

    private UIElement Row(LauncherItem item, int index, int count)
    {
        var grid = new Grid { ColumnSpacing = 8, Padding = new Thickness(4) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Ident(grid, "launcher.row:" + item.Id, LauncherApps.NameOf(item));

        var icon = new ContentControl { Width = 16, Height = 16, VerticalAlignment = VerticalAlignment.Center };
        if (item.IsCommand) icon.Content = new FontIcon { Glyph = "", FontSize = 14 };
        else _ = ShowIconAsync(icon, item.AppPath!);
        grid.Children.Add(icon);

        var details = new StackPanel { Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        if (item.Kind is LauncherCommandKind command)
        {
            var label = new TextBox { Text = command.Label, PlaceholderText = "Name (optional)" };
            Ident(label, "launcher.name:" + item.Id, "Name of the command");
            var text = new TextBox { Text = command.Command };
            Ident(text, "launcher.command:" + item.Id, "Command");
            label.TextChanged += (_, _) => Change(item, command with { Label = label.Text });
            text.TextChanged += (_, _) => Change(item, command with { Command = text.Text });
            details.Children.Add(label);
            details.Children.Add(text);
        }
        else
        {
            var name = new TextBlock { Text = LauncherApps.NameOf(item), TextTrimming = TextTrimming.CharacterEllipsis };
            Ident(name, "launcher.name:" + item.Id, LauncherApps.NameOf(item));
            ToolTipService.SetToolTip(name, item.AppPath);
            details.Children.Add(name);
        }
        Grid.SetColumn(details, 1);
        grid.Children.Add(details);

        var when = WhenPicker(item);
        Grid.SetColumn(when, 2);
        grid.Children.Add(when);

        var keys = new TextBlock
        {
            Text = index < LauncherRules.ShortcutCount ? "Alt+" + (index + 1) : "", Width = 44, VerticalAlignment = VerticalAlignment.Center, Foreground = Secondary(),
        };
        Ident(keys, "launcher.keys:" + item.Id, index < LauncherRules.ShortcutCount ? "Alt+" + (index + 1) : "No shortcut");
        Grid.SetColumn(keys, 3);
        grid.Children.Add(keys);

        var up = new Button { Content = new FontIcon { Glyph = "", FontSize = 11 }, IsEnabled = index > 0, Padding = new Thickness(6) };
        Ident(up, "launcher.up:" + item.Id, "Move up");
        up.Click += (_, _) => Edit(draft with { Items = LauncherDraft.MovedBy(draft.Items, item.Id, -1) });
        var down = new Button { Content = new FontIcon { Glyph = "", FontSize = 11 }, IsEnabled = index < count - 1, Padding = new Thickness(6) };
        Ident(down, "launcher.down:" + item.Id, "Move down");
        down.Click += (_, _) => Edit(draft with { Items = LauncherDraft.MovedBy(draft.Items, item.Id, 1) });
        var remove = new Button { Content = new FontIcon { Glyph = "", FontSize = 11 }, Padding = new Thickness(6) };
        Ident(remove, "launcher.remove:" + item.Id, $"Remove {LauncherApps.NameOf(item)}");
        remove.Click += (_, _) => Edit(draft with { Items = draft.Items.Where(i => i.Id != item.Id).ToList() });
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, Children = { up, down, remove } };
        Grid.SetColumn(buttons, 4);
        Grid.SetColumnSpan(buttons, 2);
        grid.Children.Add(buttons);
        return grid;
    }

    private void Change(LauncherItem item, LauncherItemKind kind)
    {
        // typing into a row's box changes the draft in place: no new rows (the caret stays)
        draft = draft with { Items = draft.Items.Select(i => i.Id == item.Id ? i with { Kind = kind } : i).ToList(), Source = LauncherDraft.SourceKind.Custom };
        Say(null);
        SyncRadios();
    }

    private FrameworkElement WhenPicker(LauncherItem item)
    {
        var choice = item.ShowWhen.Choice;
        var box = new ComboBox { Width = 230, VerticalAlignment = VerticalAlignment.Center };
        Ident(box, "launcher.when:" + item.Id, "Show when");
        var entries = new List<(string Id, string Text)> { ("always", "Always") };
        entries.AddRange(LauncherWhenPreset.All.Select(p => (p.Id, p.Title)));
        entries.Add(("custom", "Custom pattern…"));
        foreach (var (id, text) in entries)
        {
            var line = new ComboBoxItem { Content = text, Tag = id };
            AutomationProperties.SetAutomationId(line, $"launcher.when:{item.Id}:{id}");
            AutomationProperties.SetName(line, text);
            box.Items.Add(line);
        }
        box.SelectedIndex = choice.Kind switch
        {
            LauncherShowWhen.ChoiceKind.Always => 0,
            LauncherShowWhen.ChoiceKind.Preset => 1 + LauncherWhenPreset.All.ToList().IndexOf(choice.Preset!),
            _ => entries.Count - 1,
        };
        var pattern = new TextBox { Text = item.ShowWhen.PatternText, PlaceholderText = "*.csproj, *.sln", Visibility = choice.Kind == LauncherShowWhen.ChoiceKind.Custom ? Visibility.Visible : Visibility.Collapsed };
        Ident(pattern, "launcher.pattern:" + item.Id, "Pattern");
        box.SelectionChanged += (_, _) =>
        {
            if (building || box.SelectedItem is not ComboBoxItem { Tag: string id }) return;
            var next = id switch
            {
                "always" => LauncherShowWhen.From(LauncherShowWhen.ChoiceKind.Always, null, item.ShowWhen),
                "custom" => LauncherShowWhen.From(LauncherShowWhen.ChoiceKind.Custom, null, item.ShowWhen),
                _ => LauncherShowWhen.From(LauncherShowWhen.ChoiceKind.Preset, LauncherWhenPreset.All.First(p => p.Id == id), item.ShowWhen),
            };
            Edit(draft with { Items = draft.Items.Select(i => i.Id == item.Id ? i with { ShowWhen = next } : i).ToList() });
        };
        pattern.TextChanged += (_, _) => Change2(item, LauncherShowWhen.Custom(pattern.Text), pattern.Text);
        return new StackPanel { Spacing = 4, Children = { box, pattern } };
    }

    private void Change2(LauncherItem item, LauncherShowWhen when, string text)
    {
        // an empty field is a blank pattern (Save refuses it), not "always"
        var next = text.Trim().Length == 0 ? LauncherShowWhen.Has([""]) : when;
        draft = draft with { Items = draft.Items.Select(i => i.Id == item.Id ? i with { ShowWhen = next } : i).ToList(), Source = LauncherDraft.SourceKind.Custom };
        Say(null);
        SyncRadios();
    }

    private async Task ShowIconAsync(ContentControl holder, string path)
    {
        var source = await window.Services.Icons.LoadOwnAsync(path);
        holder.Content = source != null ? new Image { Source = source, Width = 16, Height = 16 } : new FontIcon { Glyph = "", FontSize = 14 };
    }

    /// <summary>What a test reads.</summary>
    public object Describe() => new
    {
        folder,
        source = draft.Source.ToString().ToLowerInvariant(),
        inherit = draft.Inherit,
        inheritedFrom = inherited.Folder,
        problem = Problem,
        items = draft.Items.Select(i => new
        {
            id = i.Id, title = LauncherApps.NameOf(i), command = (i.Kind as LauncherCommandKind)?.Command, path = i.AppPath,
            showWhen = i.ShowWhen.Patterns, summary = i.ShowWhen.Summary,
        }).ToList(),
    };
}

/// <summary>Asks for a program: the file picker, or under <c>SE_E2E=1</c> the file <c>e2e-launcher-pick.json</c> (<c>{"path": …}</c>, used up when read; none = cancelled).</summary>
internal static class Pick
{
    public static async Task<string?> AppAsync(WindowContext window)
    {
        var services = window.Services;
        if (services.Environment.IsE2E)
        {
            var file = Path.Combine(services.Environment.UserData, "e2e-launcher-pick.json");
            try
            {
                if (!File.Exists(file)) return null;
                var text = await File.ReadAllTextAsync(file);
                File.Delete(file);
                using var document = System.Text.Json.JsonDocument.Parse(text);
                return document.RootElement.TryGetProperty("path", out var p) ? p.GetString() : null;
            }
            catch (Exception e) when (e is IOException or System.Text.Json.JsonException) { return null; }
        }
        var picker = new Windows.Storage.Pickers.FileOpenPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.ComputerFolder };
        picker.FileTypeFilter.Add(".exe");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, window.Host?.Handle ?? 0);
        var file2 = await picker.PickSingleFileAsync();
        return file2?.Path;
    }
}
