using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewArchive;

/// <summary>
/// The inside of a ZIP in the pane (w_34): a tree of names and sizes read from the central directory at the END of the file — nothing
/// of any entry is read, nothing is extracted to look — with Extract here / Extract to… (w_30's commands). Folders open lazily, so
/// 10,000 rows cost the screenful that is shown.
/// </summary>
internal sealed class ZipRenderer : IPreviewRenderer
{
    private readonly WindowContext window;
    private readonly Grid root = new();
    private readonly TreeView tree = new();
    private readonly TextBlock header = new(), count = new(), detail = new(), message = new();
    private readonly Button extractHere = new(), extractTo = new();
    private FileEntry entry;
    private CancellationTokenSource cancel = new();
    private ZipTree? zip;
    private string state = "loading", messageText = "";
    private readonly Dictionary<TreeViewNode, ZipTreeNode> nodes = [];
    private bool disposed;

    public ZipRenderer(WindowContext window, FileEntry entry)
    {
        this.window = window;
        this.entry = entry;
        ZipLoading.RendererMade();
        AutomationProperties.SetAutomationId(root, "preview.archive");
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var top = new StackPanel { Spacing = 2, Margin = new Thickness(0, 0, 0, 6) };
        header.Text = ZipPreviewText.Note;
        header.FontSize = 11;
        header.Opacity = 0.7;
        AutomationProperties.SetAutomationId(header, "preview.archive.header");
        count.Text = ZipPreviewText.Reading;
        count.FontSize = 12;
        AutomationProperties.SetAutomationId(count, "preview.archive.count");
        top.Children.Add(header);
        top.Children.Add(count);
        root.Children.Add(top);

        tree.SelectionMode = TreeViewSelectionMode.Single;
        tree.CanDragItems = false;
        tree.AllowDrop = false;
        tree.Expanding += OnExpanding;
        tree.SelectionChanged += (_, _) => ShowDetail();
        AutomationProperties.SetAutomationId(tree, "preview.archive.tree");
        AutomationProperties.SetName(tree, "Contents of " + entry.Name);
        Grid.SetRow(tree, 1);
        root.Children.Add(tree);

        message.TextWrapping = TextWrapping.Wrap;
        message.TextAlignment = TextAlignment.Center;
        message.HorizontalAlignment = HorizontalAlignment.Center;
        message.VerticalAlignment = VerticalAlignment.Center;
        message.Margin = new Thickness(16);
        message.Opacity = 0.7;
        message.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(message, "preview.message");
        Grid.SetRow(message, 1);
        root.Children.Add(message);

        detail.FontSize = 11;
        detail.Opacity = 0.7;
        detail.TextTrimming = TextTrimming.CharacterEllipsis;
        detail.Margin = new Thickness(0, 6, 0, 0);
        AutomationProperties.SetAutomationId(detail, "preview.archive.detail");
        Grid.SetRow(detail, 2);
        root.Children.Add(detail);

        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Margin = new Thickness(0, 8, 0, 0) };
        Style(extractHere, "Extract here", "archive.extract-here");
        Style(extractTo, "Extract to…", "archive.extract-to");
        buttons.Children.Add(extractHere);
        buttons.Children.Add(extractTo);
        Grid.SetRow(buttons, 3);
        root.Children.Add(buttons);
        extractHere.IsEnabled = extractTo.IsEnabled = false;

        Load();
    }

    public FrameworkElement Element => root;

    private void Style(Button button, string text, string command)
    {
        button.Content = text;
        AutomationProperties.SetAutomationId(button, "preview.archive." + command.Split('.')[1]);
        AutomationProperties.SetName(button, text);
        // w_30's commands: the same ones the File menu and the right-click menu run, on the archive that is selected
        button.Click += async (_, _) => await window.RunAsync(command);
    }

    // MARK: loading

    private void Load()
    {
        cancel.Cancel();
        cancel = new CancellationTokenSource();
        var token = cancel.Token;
        var asked = entry;
        state = "loading";
        _ = RunAsync();

        async Task RunAsync()
        {
            try
            {
                var result = await ZipLoading.LoadAsync(asked.Path, token);
                if (token.IsCancellationRequested || disposed) return;
                Show(result);
            }
            catch (OperationCanceledException) { }
            catch (Exception) when (token.IsCancellationRequested || disposed) { }
            catch (ZipException error) { Fail(ZipPreviewText.Message(error)); }
            catch (Exception) { Fail("This archive can’t be shown."); }
        }
    }

    private void Show(ZipTree built)
    {
        zip = built;
        nodes.Clear();
        tree.RootNodes.Clear();
        foreach (var top in built.Roots) tree.RootNodes.Add(Make(top));
        // a lone top folder is the archive: show it open
        if (tree.RootNodes is [{ HasUnrealizedChildren: true } only]) only.IsExpanded = true;
        state = "ready";
        message.Visibility = Visibility.Collapsed;
        tree.Visibility = Visibility.Visible;
        count.Text = ZipPreviewText.Count(built);
        extractHere.IsEnabled = extractTo.IsEnabled = true;
        ShowDetail();
        var more = built.More;
        if (more > 0) detail.Text += (detail.Text.Length > 0 ? " · " : "") + $"and {more:N0} more";
    }

    private void Fail(string text)
    {
        state = "failed";
        messageText = text;
        zip = null;
        tree.Visibility = Visibility.Collapsed;
        message.Text = text;
        message.Visibility = Visibility.Visible;
        count.Text = "";
        detail.Text = "";
        extractHere.IsEnabled = extractTo.IsEnabled = false;
    }

    private TreeViewNode Make(ZipTreeNode item)
    {
        var node = new TreeViewNode { Content = Row(item), HasUnrealizedChildren = item.IsFolder && item.Children.Count > 0 };
        nodes[node] = item;
        return node;
    }

    private static FrameworkElement Row(ZipTreeNode item)
    {
        var row = new Grid { ColumnSpacing = 6, MinHeight = 28 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var icon = new FontIcon { Glyph = item.IsFolder ? "" : "", FontSize = 14, Opacity = 0.8 };
        var name = new TextBlock { Text = item.Name, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
        ToolTipService.SetToolTip(name, item.Path);
        Grid.SetColumn(name, 1);
        row.Children.Add(icon);
        row.Children.Add(name);
        if (item.Size is { } size)
        {
            var text = new TextBlock { Text = Formatting.FormatSize((long)Math.Min(size, long.MaxValue)), FontSize = 11, Opacity = 0.7, VerticalAlignment = VerticalAlignment.Center };
            AutomationProperties.SetAutomationId(text, "archive.size:" + item.Path);
            Grid.SetColumn(text, 2);
            row.Children.Add(text);
        }
        AutomationProperties.SetAutomationId(row, "archive.row:" + item.Path);
        AutomationProperties.SetName(row, item.Name);
        row.Tag = item;
        return row;
    }

    private void OnExpanding(TreeView sender, TreeViewExpandingEventArgs args)
    {
        var node = args.Node;
        if (!node.HasUnrealizedChildren) return;
        node.HasUnrealizedChildren = false;
        if (nodes.TryGetValue(node, out var item))
            foreach (var child in item.Children) node.Children.Add(Make(child));
    }

    private void ShowDetail()
    {
        if (zip == null) return;
        if (tree.SelectedNode is { } selected && nodes.TryGetValue(selected, out var item))
            detail.Text = item.IsFolder ? $"{item.Name} · {Formatting.ItemCount(Count(item))}"
                : $"{item.Name} · {Formatting.FormatSize((long)Math.Min(item.Size ?? 0, long.MaxValue))}";
        else detail.Text = ZipPreviewText.Totals(zip);
    }

    private static int Count(ZipTreeNode folder) => folder.Children.Count;

    public bool Update(FileEntry changed)
    {
        entry = changed;
        AutomationProperties.SetName(tree, "Contents of " + changed.Name);
        Load();
        return true;
    }

    public object? TestState
    {
        get
        {
            var rows = new List<object>();
            void Walk(IList<TreeViewNode> level, int depth)
            {
                foreach (var node in level)
                {
                    if (rows.Count >= 300) return;
                    if (!nodes.TryGetValue(node, out var item)) continue;
                    rows.Add(new { name = item.Name, id = item.Path, depth, folder = item.IsFolder, size = item.Size, expanded = node.IsExpanded });
                    if (node.IsExpanded) Walk(node.Children, depth + 1);
                }
            }
            Walk(tree.RootNodes, 0);
            return new
            {
                state, items = zip?.ItemCount, files = zip?.Files, folders = zip?.Folders, more = zip?.More, truncated = zip?.IsCut,
                total = zip?.TotalSize, header = header.Text, count = count.Text, detail = detail.Text,
                message = message.Visibility == Visibility.Visible ? messageText : null,
                buttons = new { here = extractHere.IsEnabled, to = extractTo.IsEnabled },
                rowCount = rows.Count, rows,
                selected = tree.SelectedNode is { } s && nodes.TryGetValue(s, out var picked) ? picked.Path : null,
            };
        }
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        cancel.Cancel();
        ZipLoading.RendererLet();
        nodes.Clear();
        tree.RootNodes.Clear();
    }
}

/// <summary>
/// Reads archives' tables of contents off the UI thread, two at a time, the newest first (a renderer let go of leaves the queue
/// unread). Only the central directory is read: nothing of any entry's data.
/// </summary>
internal static class ZipLoading
{
    private static readonly LifoQueue Gate = new(2, "SuperExplorer preview archives");
    private static int requests, opened, failed, cancelled, live;

    public static void RendererMade() => Interlocked.Increment(ref live);
    public static void RendererLet() => Interlocked.Decrement(ref live);

    public static object Stats => new
    {
        requests = Volatile.Read(ref requests), opened = Volatile.Read(ref opened), failed = Volatile.Read(ref failed),
        cancelled = Volatile.Read(ref cancelled), waiting = Gate.WaitingCount, peakInFlight = Gate.PeakRunning, liveRenderers = Volatile.Read(ref live),
    };

    public static async Task<ZipTree> LoadAsync(string path, CancellationToken token)
    {
        Interlocked.Increment(ref requests);
        try
        {
            var built = await Gate.Run(() =>
            {
                token.ThrowIfCancellationRequested();
                using var stream = new FileStream(PathUtil.ForApi(path), FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                var entries = ZipReader.ReadAll(stream);
                token.ThrowIfCancellationRequested();
                return ZipTree.Build(entries);
            }, token);
            Interlocked.Increment(ref opened);
            return built;
        }
        catch (OperationCanceledException) { Interlocked.Increment(ref cancelled); throw; }
        catch (Exception) { Interlocked.Increment(ref failed); throw; }
    }
}
