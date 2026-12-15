using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.BatchRename;

/// <summary>
/// F2 with several items selected: a dialog with Replace text / Add text / Format, a live preview of every new name with the ones
/// that can't be used flagged, and Rename, which is all or nothing and ONE step of Undo. The rules are Core's
/// (<see cref="Core.BatchRename"/>, <see cref="RenameRunner"/>). The one-item F2 is File operations' own (<c>file.rename</c> hands
/// several items to <see cref="BatchRenameDialog.RunAsync"/>).
/// </summary>
public sealed class BatchRenameFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.TestStates.Add(new TestStateContribution("batchrename", 72, _ => BatchRenameDialog.Current?.Describe()));
        // a test cannot press a ComboBox's popup: it picks the mode through this
        app.TestCommands.Add(new TestCommandContribution("batchrename.e2e-mode", 90, (_, request) =>
        {
            BatchRenameDialog.Current?.SetMode(request.GetProperty("mode").GetString() ?? "replace");
            return Task.FromResult<object?>(new { open = BatchRenameDialog.Current != null });
        }));
    }
}

public sealed class BatchRenameDialog
{
    public static BatchRenameDialog? Current { get; private set; }
    public static readonly List<string> Told = [];
    public static int Renamed;

    private readonly WindowContext window;
    private readonly PaneId pane;
    private readonly List<BatchSource> sources;
    private readonly Dictionary<string, IReadOnlyList<string>> existing = [];
    private readonly ComboBox mode = new() { ItemsSource = new[] { "Replace text", "Add text", "Format" }, SelectedIndex = 0, MinWidth = 160 };
    private readonly TextBox find = new() { PlaceholderText = "Find" };
    private readonly TextBox replaceWith = new() { PlaceholderText = "Replace with" };
    private readonly TextBox addText = new() { PlaceholderText = "Text to add" };
    private readonly ComboBox addPosition = new() { ItemsSource = new[] { "After the name", "Before the name" }, SelectedIndex = 0 };
    private readonly ComboBox format = new() { ItemsSource = new[] { "Name and number", "Name and counter", "Name and date" }, SelectedIndex = 0 };
    private readonly TextBox customName = new() { PlaceholderText = "Name" };
    private readonly TextBox start = new() { Text = "1", Width = 80, Header = "Start at" };
    private readonly ComboBox formatPosition = new() { ItemsSource = new[] { "After the name", "Before the name" }, SelectedIndex = 0 };
    private readonly StackPanel replacePanel = new() { Spacing = 8 };
    private readonly StackPanel addPanel = new() { Spacing = 8 };
    private readonly StackPanel formatPanel = new() { Spacing = 8 };
    private readonly StackPanel rows = new() { Spacing = 2 };
    private readonly TextBlock note = new() { TextWrapping = TextWrapping.WrapWholeWords, Opacity = 0.7 };
    private ContentDialog? dialog;
    private IReadOnlyList<BatchPreview> previews = [];
    private BatchSummary summary = new(0, 0);

    private BatchRenameDialog(WindowContext window, PaneId pane, List<BatchSource> sources)
    {
        this.window = window;
        this.pane = pane;
        this.sources = sources;
    }

    /// <summary>Opens the dialog for <paramref name="paths"/>; returns when it is closed (and the rename, if chosen, is done).</summary>
    public static async Task RunAsync(WindowContext window, PaneId pane, IReadOnlyList<FileEntry> items)
    {
        if (Current != null || window.Root?.XamlRoot is not { } xamlRoot) return;
        if (!Core.BatchRename.CanRenameTogether(items.Select(i => i.Path)))
        {
            Told.Add("nested");
            await window.TellAsync("These items can’t be renamed together.", "One of them is inside another. Select them separately.");
            return;
        }
        var sources = items.Select(i => new BatchSource(i.Path, i.IsDirectory, i.Modified ?? DateTime.UtcNow)).ToList();
        var sheet = new BatchRenameDialog(window, pane, sources);
        Current = sheet;
        try { await sheet.ShowAsync(xamlRoot); }
        finally { Current = null; }
    }

    private async Task ShowAsync(XamlRoot xamlRoot)
    {
        // every name already in the folders, hidden ones too: the listing a pane shows leaves some out
        foreach (var folder in sources.Select(s => s.Folder).Distinct(PathUtil.Comparer))
            existing[folder] = await Task.Run(() =>
            {
                try { return (IReadOnlyList<string>)Directory.EnumerateFileSystemEntries(PathUtil.ForApi(folder)).Select(Path.GetFileName).OfType<string>().ToList(); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return []; }
            });

        Ident(mode, "rename.mode", "How to rename");
        Ident(find, "rename.find", "Find"); Ident(replaceWith, "rename.replace-with", "Replace with");
        Ident(addText, "rename.add-text", "Text to add"); Ident(addPosition, "rename.add-position", "Where to add it");
        Ident(format, "rename.format", "Numbering"); Ident(customName, "rename.custom-name", "Name");
        Ident(start, "rename.start", "Start at"); Ident(formatPosition, "rename.format-position", "Where the number goes");
        Ident(rows, "rename.preview", "New names"); Ident(note, "rename.note", "Summary");
        replacePanel.Children.Add(find); replacePanel.Children.Add(replaceWith);
        addPanel.Children.Add(addText); addPanel.Children.Add(addPosition);
        formatPanel.Children.Add(format); formatPanel.Children.Add(customName); formatPanel.Children.Add(start); formatPanel.Children.Add(formatPosition);

        mode.SelectionChanged += (_, _) => Refresh();
        foreach (var box in new[] { find, replaceWith, addText, customName, start }) box.TextChanged += (_, _) => Refresh();
        foreach (var box in new[] { addPosition, format, formatPosition }) box.SelectionChanged += (_, _) => Refresh();

        var content = new StackPanel { Spacing = 10, Width = 480 };
        content.Children.Add(mode);
        content.Children.Add(replacePanel); content.Children.Add(addPanel); content.Children.Add(formatPanel);
        content.Children.Add(new ScrollViewer { MaxHeight = 220, Content = rows, BorderBrush = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"], BorderThickness = new Thickness(1) });
        content.Children.Add(note);

        dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root!.ActualTheme,
            Title = sources.Count == 1 ? "Rename" : $"Rename {sources.Count} items",
            Content = content, PrimaryButtonText = "Rename", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary,
        };
        AutomationProperties.SetAutomationId(dialog, "rename.dialog");
        Refresh();
        ContentDialogResult result;
        try { result = await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException) { return; }
        if (result != ContentDialogResult.Primary || !summary.CanRename) return;
        await ApplyAsync(Core.BatchRename.Pairs(previews));
    }

    private BatchSettings Settings() => new()
    {
        Mode = mode.SelectedIndex switch { 1 => BatchMode.Add, 2 => BatchMode.Format, _ => BatchMode.Replace },
        Find = find.Text, ReplaceWith = replaceWith.Text,
        AddText = addText.Text, AddPosition = addPosition.SelectedIndex == 1 ? BatchPosition.Before : BatchPosition.After,
        Format = format.SelectedIndex switch { 1 => BatchFormat.Counter, 2 => BatchFormat.Date, _ => BatchFormat.Index },
        CustomName = customName.Text, Start = start.Text,
        FormatPosition = formatPosition.SelectedIndex == 1 ? BatchPosition.Before : BatchPosition.After,
    };

    public void SetMode(string name) => mode.SelectedIndex = name switch { "add" => 1, "format" => 2, _ => 0 };

    private void Refresh()
    {
        replacePanel.Visibility = mode.SelectedIndex == 0 ? Visibility.Visible : Visibility.Collapsed;
        addPanel.Visibility = mode.SelectedIndex == 1 ? Visibility.Visible : Visibility.Collapsed;
        formatPanel.Visibility = mode.SelectedIndex == 2 ? Visibility.Visible : Visibility.Collapsed;
        previews = Core.BatchRename.Preview(sources, Settings(), existing);
        summary = Core.BatchRename.Summary(previews);

        rows.Children.Clear();
        foreach (var preview in previews)
        {
            var line = new StackPanel { Spacing = 0, Padding = new Thickness(6, 2, 6, 2) };
            var text = new TextBlock
            {
                Text = preview.Changed ? $"{preview.OldName}  →  {preview.NewName}" : preview.OldName,
                TextTrimming = TextTrimming.CharacterEllipsis, Opacity = preview.Changed ? 1 : 0.6,
            };
            AutomationProperties.SetAutomationId(text, "rename.row:" + preview.Path);
            AutomationProperties.SetName(text, text.Text);
            line.Children.Add(text);
            if (preview.Problem is { } problem)
            {
                var why = new TextBlock { Text = problem.Message, FontSize = 12, Foreground = new SolidColorBrush(Microsoft.UI.Colors.IndianRed) };
                AutomationProperties.SetAutomationId(why, "rename.problem:" + preview.Path);
                line.Children.Add(why);
            }
            rows.Children.Add(line);
        }
        note.Text = summary.Conflicts > 0
            ? (summary.Conflicts == 1 ? "1 name can’t be used." : $"{summary.Conflicts} names can’t be used.")
            : summary.Changes == 0 ? "No name changes yet." : summary.Changes == 1 ? "1 item will be renamed." : $"{summary.Changes} items will be renamed.";
        if (dialog != null) dialog.IsPrimaryButtonEnabled = summary.CanRename;
    }

    /// <summary>All or nothing, off the UI thread, ONE journal entry for every item (so one Ctrl+Z takes the whole batch back).</summary>
    private async Task ApplyAsync(IReadOnlyList<RenamePair> pairs)
    {
        var services = window.Services;
        var disk = new UndoDisk(services.TestRecycleBin, services.Environment.Home);
        BatchRenameResult result;
        using (services.Directories.ReleaseWatches(pairs.Select(p => p.From).ToList()))
            result = await Task.Run(() => RenameRunner.Run(pairs, disk));
        if (result.Items.Count > 0)
        {
            services.Journal.Record(JournalOp.Rename, result.Items);
            Renamed += result.Items.Count;
        }
        var folder = PathUtil.Parent(pairs[0].From);
        if (window.Model.State.Pane(pane) is { } state && PathUtil.Same(state.Path, folder))
        {
            await window.Model.ReloadAsync(pane);
            if (result.Items.Count > 0) window.Model.SetSelection(pane, result.Items.Select(i => i.To).OfType<string>().ToList());
        }
        if (result.Failures.Count > 0 || result.Stranded.Count > 0)
        {
            var detail = result.Failures.Count > 0 ? result.Failures[0].Sentence : "";
            if (result.Stranded.Count > 0)
                detail += (detail.Length > 0 ? " " : "") + "Some items could not be put back and keep a temporary name: " + string.Join(", ", result.Stranded.Select(s => PathUtil.Name(s.To ?? s.From ?? "")));
            Told.Add(detail);
            await window.TellAsync("The items couldn’t be renamed.", detail);
        }
    }

    public object Describe() => new
    {
        open = true,
        title = dialog?.Title?.ToString(),
        mode = mode.SelectedIndex switch { 1 => "add", 2 => "format", _ => "replace" },
        note = note.Text,
        canRename = summary.CanRename,
        rows = previews.Select(p => new { path = p.Path, oldName = p.OldName, newName = p.NewName, problem = p.Problem?.Id, message = p.Problem?.Message }).ToList(),
        told = Told.ToList(),
        renamed = Renamed,
    };

    private static void Ident(DependencyObject element, string id, string name)
    {
        AutomationProperties.SetAutomationId(element, id);
        AutomationProperties.SetName(element, name);
    }
}
