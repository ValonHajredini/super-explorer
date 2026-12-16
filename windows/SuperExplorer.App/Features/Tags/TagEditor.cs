using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Shapes;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Tags;

/// <summary>
/// The Tags… editor (File ▸ Tags ▸ Tags…, the right-click menu): a text box that adds a tag by its name (Enter), and under it the tags to
/// click — the seven colours, the other tags in use, and any the selection wears — each with a check (every selected file has it), a dash
/// (some do) or nothing. A change is applied as it is made, so each one is its own step of Edit ▸ Undo; Done only closes the box.
/// </summary>
internal sealed class TagEditor
{
    private static TagEditor? current;
    /// <summary>The editor that is open now, if any (the test state reads it).</summary>
    public static TagEditor? Current => current;

    private readonly WindowContext window;
    private readonly TagStore store;
    private readonly IReadOnlyList<string> paths;
    private readonly TextBox field = new() { PlaceholderText = "Add a tag", MaxLength = TagNames.MaxLength };
    private readonly StackPanel list = new() { Spacing = 2 };
    private readonly TextBlock title = new();
    private readonly Dictionary<string, (CheckBox Box, TagCoverage Coverage)> rows = new(StringComparer.Ordinal);
    private List<FileTag> known = [];
    private bool busy, refreshing;

    private TagEditor(WindowContext window, IReadOnlyList<string> paths)
    {
        this.window = window;
        this.paths = paths;
        store = TagStore.For(window.Services);
    }

    public static async Task ShowAsync(WindowContext window, IReadOnlyList<string> paths)
    {
        if (paths.Count == 0 || window.Root?.XamlRoot is not { } xamlRoot || current != null) return;
        var editor = new TagEditor(window, paths);
        current = editor;
        var name = paths.Count == 1 ? PathUtil.Name(paths[0]) : paths.Count + " items";
        editor.title.Text = "Tags for " + (paths.Count == 1 ? $"“{name}”" : name);
        editor.title.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        editor.Build();
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root.ActualTheme, Title = "Tags", CloseButtonText = "Done",
            DefaultButton = ContentDialogButton.Close, Content = editor.Layout(),
        };
        AutomationProperties.SetAutomationId(dialog, "tags.editor");
        try { await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException) { } // another dialog is already up
        finally { current = null; }
    }

    private FrameworkElement Layout()
    {
        AutomationProperties.SetAutomationId(field, "tags.editor.field");
        AutomationProperties.SetName(field, "Add a tag");
        AutomationProperties.SetAutomationId(list, "tags.editor.list");
        AutomationProperties.SetAutomationId(title, "tags.editor.title");
        field.Loaded += (_, _) => field.Focus(FocusState.Programmatic);
        field.KeyDown += (_, args) =>
        {
            if (args.Key != Windows.System.VirtualKey.Enter) return;
            args.Handled = true;
            _ = AddTypedAsync();
        };
        var panel = new StackPanel { Spacing = 10, MinWidth = 320 };
        panel.Children.Add(title);
        panel.Children.Add(field);
        panel.Children.Add(new ScrollViewer { Content = list, MaxHeight = 280, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        return panel;
    }

    /// <summary>The tags to click: the standard ones, the others in use, and those the selection wears that are neither.</summary>
    private void Build()
    {
        var worn = store.LookNow(paths).SelectMany(t => t ?? []).ToList();
        var inUse = store.Index.InUse().Concat(worn.GroupBy(t => TagNames.Fold(t.Name)).Select(g => (g.First().Name, g.Count())));
        known = TagSidebar.Rows(inUse.GroupBy(t => TagNames.Fold(t.Item1)).Select(g => (g.First().Item1, g.Max(t => t.Item2))), store.Colors.ColorOf)
            .Concat(worn.Select(store.Colors.Resolve)).GroupBy(t => TagNames.Fold(t.Name)).Select(g => g.First()).ToList();
        list.Children.Clear();
        rows.Clear();
        foreach (var tag in known) list.Children.Add(Row(tag));
        Refresh();
    }

    private CheckBox Row(FileTag tag)
    {
        var dot = new Ellipse { Width = 12, Height = 12, VerticalAlignment = VerticalAlignment.Center };
        if (tag.Color == TagColor.None)
        {
            dot.Stroke = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
            dot.StrokeThickness = 1.5;
        }
        else dot.Fill = new Microsoft.UI.Xaml.Media.SolidColorBrush(TagDotsStrip.Rgb(tag.Color));
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        content.Children.Add(dot);
        content.Children.Add(new TextBlock { Text = tag.Name, VerticalAlignment = VerticalAlignment.Center });
        var box = new CheckBox { Content = content, IsThreeState = true, MinWidth = 0 };
        AutomationProperties.SetAutomationId(box, "tags.editor.row:" + tag.Name);
        AutomationProperties.SetName(box, tag.Name);
        // the state events, not Click: a click, a key and an assistive technology's Toggle all raise them (Toggle raises no Click)
        void Changed(object sender, RoutedEventArgs args)
        {
            if (!refreshing) _ = ToggleAsync(tag);
        }
        box.Checked += Changed;
        box.Unchecked += Changed;
        box.Indeterminate += Changed;
        rows[tag.Name] = (box, TagCoverage.None);
        return box;
    }

    private void Refresh()
    {
        var states = store.LookNow(paths);
        refreshing = true;
        foreach (var tag in known)
        {
            var coverage = TagCoverages.OfPartlyKnown(tag.Name, states);
            var (box, _) = rows[tag.Name];
            rows[tag.Name] = (box, coverage);
            box.IsChecked = coverage switch { TagCoverage.All => true, TagCoverage.Some => null, _ => false };
        }
        refreshing = false;
    }

    private async Task ToggleAsync(FileTag tag)
    {
        if (busy) return;
        busy = true;
        try
        {
            // what the click means comes from the state BEFORE the box cycled
            var coverage = rows[tag.Name].Coverage;
            await store.ApplyAsync(window, coverage.Adds() ? new TagEditOp.Add(tag) : new TagEditOp.Remove(tag.Name), paths);
            Refresh();
        }
        finally { busy = false; }
    }

    private async Task AddTypedAsync()
    {
        if (busy) return;
        var typed = field.Text;
        if (TagSuggestions.TagToAdd(typed, known) is not { } tag) return;
        busy = true;
        try
        {
            await store.ApplyAsync(window, new TagEditOp.Add(tag), paths);
            field.Text = "";
            if (known.All(k => !TagNames.Same(k.Name, tag.Name)))
            {
                var made = store.Colors.Resolve(tag);
                known.Add(made);
                list.Children.Add(Row(made));
            }
            Refresh();
        }
        finally { busy = false; }
    }

    public object Describe() => new
    {
        open = true,
        title = title.Text,
        items = paths.Count,
        field = field.Text,
        rows = known.Select(t => new
        {
            name = t.Name, color = t.Color.ToString().ToLowerInvariant(),
            state = rows.TryGetValue(t.Name, out var row) ? row.Coverage.ToString().ToLowerInvariant() : "none",
        }).ToList(),
    };
}
