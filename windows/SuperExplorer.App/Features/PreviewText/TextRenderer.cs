using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.System;

namespace SuperExplorer.App.Features.TextPreview;

/// <summary>The few things the pane's commands need from the text renderer.</summary>
internal interface IPreviewTextHost
{
    bool IsMarkdown { get; }
    bool ShowsSource { get; }
    void ToggleMarkdown();
    void OpenFind();
    string? WholeText { get; }
}

/// <summary>
/// A text, code or Markdown file in the pane: coloured and numbered lines (a row each, so 20,000 lines are only as heavy as the
/// screenful that is mounted), or the rendered Markdown. Read off the UI thread and cancelled the moment the selection moves on;
/// the file is never run, a link is never followed without asking and a Markdown image is never loaded.
/// </summary>
internal sealed class TextRenderer : IPreviewRenderer, IPreviewTextHost
{
    private static readonly Microsoft.UI.Xaml.Media.FontFamily Mono = new("Cascadia Mono, Consolas");
    private const double LineHeight = 17;

    private readonly WindowContext window;
    private readonly Grid root = new();
    private readonly Grid findBar = new();
    private readonly TextBox findBox = new();
    private readonly TextBlock findCount = new();
    private readonly Grid host = new();
    private readonly TextBlock message = new();
    private readonly TextBlock note = new();
    private readonly SelectorBar mode = new();
    private readonly Grid footer = new();
    private readonly SelectorBarItem renderedItem = new() { Text = "Rendered" };
    private readonly SelectorBarItem sourceItem = new() { Text = "Source" };
    private readonly Dictionary<int, TextBlock> mounted = [];
    private CancellationTokenSource cancel = new();
    private FileEntry entry;
    private LoadedText? loaded;
    private TextPalette palette;
    private MarkdownView? markdown;
    private ScrollViewer? scroll;
    private ItemsRepeater? repeater;
    private string state = "loading";
    private bool disposed, switching;
    private int gutterDigits;
    private double restoreOffset = -1;

    // find
    private readonly List<(int Line, int Start, int Length)> matches = [];
    private int current = -1;
    private string findQuery = "";
    private bool findOpen, findCapped;
    private CancellationTokenSource findCancel = new();

    // links
    private readonly List<object> asked = [];
    private ContentDialog? linkDialog;
    private string? forcedAnswer;
    private string lastLink = "none";

    public TextRenderer(WindowContext window, FileEntry entry)
    {
        this.window = window;
        this.entry = entry;
        palette = new TextPalette(window.Root?.ActualTheme ?? ElementTheme.Default);
        TextLoading.RendererMade();
        TextStore.Changed += OnSettingChanged;

        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        AutomationProperties.SetAutomationId(root, "preview.text");

        BuildFindBar();
        Grid.SetRow(findBar, 0);
        root.Children.Add(findBar);

        Grid.SetRow(host, 1);
        root.Children.Add(host);

        message.TextWrapping = TextWrapping.Wrap;
        message.TextAlignment = TextAlignment.Center;
        message.HorizontalAlignment = HorizontalAlignment.Center;
        message.VerticalAlignment = VerticalAlignment.Center;
        message.Margin = new Thickness(16);
        message.Opacity = 0.7;
        message.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(message, "preview.message");
        host.Children.Add(message);

        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.Margin = new Thickness(0, 4, 0, 0);
        note.FontSize = 12;
        note.Opacity = 0.7;
        note.TextWrapping = TextWrapping.Wrap;
        note.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetAutomationId(note, "preview.text.note");
        footer.Children.Add(note);

        mode.Items.Add(renderedItem);
        mode.Items.Add(sourceItem);
        mode.Visibility = Visibility.Collapsed;
        mode.SelectionChanged += (_, _) =>
        {
            if (switching) return;
            var wantSource = ReferenceEquals(mode.SelectedItem, sourceItem);
            if (wantSource != ShowsSource) TextStore.Set(window.Services, new PreviewTextSettings(wantSource));
        };
        AutomationProperties.SetAutomationId(mode, "preview.text.mode");
        AutomationProperties.SetAutomationId(renderedItem, "preview.text.mode.rendered");
        AutomationProperties.SetAutomationId(sourceItem, "preview.text.mode.source");
        AutomationProperties.SetName(renderedItem, "Rendered");
        AutomationProperties.SetName(sourceItem, "Source");
        Grid.SetColumn(mode, 1);
        footer.Children.Add(mode);

        var find = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 14 }, Padding = new Thickness(7, 5, 7, 5),
            Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
        };
        ToolTipService.SetToolTip(find, "Find in text");
        AutomationProperties.SetName(find, "Find in text");
        AutomationProperties.SetAutomationId(find, "preview.text.find-button");
        find.Click += (_, _) => OpenFind();
        Grid.SetColumn(find, 2);
        footer.Children.Add(find);
        Grid.SetRow(footer, 2);
        footer.Visibility = Visibility.Collapsed;
        root.Children.Add(footer);

        Load();
    }

    public FrameworkElement Element => root;
    public bool IsMarkdown => loaded?.Kind.Type == TextKindType.Markdown && loaded.Content == TextDecoding.Content.Text && loaded.Failure == null;
    public bool ShowsSource => !IsMarkdown || TextStore.Get(window.Services).MarkdownSource;
    public string? WholeText => loaded is { Failure: null, Content: TextDecoding.Content.Text } l ? l.Model.Text : null;
    private bool Rendered => IsMarkdown && !ShowsSource;

    public bool Update(FileEntry next)
    {
        // the same file changed on disk: read it again and put the view back where it was
        entry = next;
        restoreOffset = scroll?.VerticalOffset ?? -1;
        Load();
        return true;
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        TextStore.Changed -= OnSettingChanged;
        cancel.Cancel();
        findCancel.Cancel();
        try { linkDialog?.Hide(); } catch (Exception) { }
        TextLoading.RendererLet();
    }

    // MARK: loading

    private void Load()
    {
        cancel.Cancel();
        cancel = new CancellationTokenSource();
        var token = cancel.Token;
        var asking = entry;
        state = "loading";
        _ = RunAsync();

        async Task RunAsync()
        {
            try
            {
                var result = await TextLoading.LoadAsync(asking, token);
                if (token.IsCancellationRequested || disposed) return;
                Show(result);
            }
            catch (OperationCanceledException) { }
            catch (Exception failure)
            {
                if (token.IsCancellationRequested || disposed) return;
                window.Services.Log.Write($"preview text failed: {failure.Message}");
                Say("unreadable", "This file can’t be read.");
            }
        }
    }

    private void Show(LoadedText result)
    {
        loaded = result;
        PreviewHub.InvalidateRows(); // the Lines and Encoding rows know the file now
        palette = new TextPalette(window.Root?.ActualTheme ?? ElementTheme.Default);
        if (result.Failure is { } failure)
        {
            Say("unreadable", failure == TextFileReader.Failure.OnlineOnly
                ? "This file is only online. Make it available on this PC to see it."
                : "This file can’t be read.");
            return;
        }
        switch (result.Content)
        {
            case TextDecoding.Content.Empty: Say("empty", "This file is empty."); return;
            case TextDecoding.Content.Binary: Say("binary", "Binary file"); return;
        }
        Mount();
    }

    private void Say(string newState, string words)
    {
        state = newState;
        ClearContent();
        footer.Visibility = Visibility.Collapsed;
        findBar.Visibility = Visibility.Collapsed;
        message.Text = words;
        message.Visibility = Visibility.Visible;
    }

    private void ClearContent()
    {
        for (var i = host.Children.Count - 1; i >= 0; i--)
            if (!ReferenceEquals(host.Children[i], message)) host.Children.RemoveAt(i);
        mounted.Clear();
        scroll = null;
        repeater = null;
        markdown = null;
        message.Visibility = Visibility.Collapsed;
    }

    /// <summary>Draws what was read in the mode the user chose (Markdown: rendered or source).</summary>
    private void Mount()
    {
        if (loaded is not { } text) return;
        ClearContent();
        footer.Visibility = Visibility.Visible;
        var model = text.Model;
        var truncation = TextDecoding.TruncationNote(model);
        var parts = new List<string>();
        if (truncation != null) parts.Add(truncation);
        if (model.LinesCut > 0) parts.Add(model.LinesCut == 1 ? "1 long line was cut" : $"{model.LinesCut:N0} long lines were cut");
        if (Rendered && text.MarkdownCut) parts.Add("Rendered from the first 300,000 characters");
        note.Text = string.Join(". ", parts);
        note.Visibility = parts.Count > 0 ? Visibility.Visible : Visibility.Collapsed;

        switching = true;
        mode.Visibility = IsMarkdown ? Visibility.Visible : Visibility.Collapsed;
        mode.SelectedItem = ShowsSource ? sourceItem : renderedItem;
        switching = false;

        if (Rendered) MountRendered(text); else MountLines(text);
        state = "ready";
        if (findOpen && !Rendered) RunFind(false);
        else if (Rendered) { findBar.Visibility = Visibility.Collapsed; }
    }

    // MARK: the lines

    private void MountLines(LoadedText text)
    {
        var lines = text.Model.Lines;
        var numbered = text.Kind.Type == TextKindType.Code || text.Kind.Type == TextKindType.Markdown;
        gutterDigits = numbered ? Math.Max(2, lines.Count.ToString().Length) : 0;
        var gutterWidth = numbered ? gutterDigits * 8.5 + 10 : 0;

        repeater = new ItemsRepeater
        {
            Layout = new StackLayout(),
            ItemsSource = Enumerable.Range(0, lines.Count).ToList(),
            ItemTemplate = new RowFactory(index => MakeRow(index, gutterWidth, numbered)),
        };
        repeater.ElementPrepared += (_, args) =>
        {
            if (args.Element is Grid { Tag: TextBlock line }) mounted[args.Index] = line;
            ApplyHighlights(args.Index);
        };
        repeater.ElementClearing += (_, args) =>
        {
            if (args.Element is Grid { Tag: TextBlock line } && mounted.FirstOrDefault(pair => ReferenceEquals(pair.Value, line)) is { Value: not null } found)
                mounted.Remove(found.Key);
        };
        scroll = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = repeater, Padding = new Thickness(0, 0, 12, 0),
        };
        AutomationProperties.SetAutomationId(scroll, "preview.text.view");
        AutomationProperties.SetName(scroll, "Text of " + entry.Name);
        host.Children.Add(scroll);
        if (restoreOffset >= 0)
        {
            var offset = restoreOffset;
            restoreOffset = -1;
            scroll.Loaded += (_, _) => scroll.ChangeView(null, offset, null, true);
        }
    }

    private FrameworkElement MakeRow(int index, double gutterWidth, bool numbered)
    {
        var text = loaded!;
        var line = text.Model.Lines[index];
        var grid = new Grid { MinHeight = LineHeight };
        if (numbered)
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(gutterWidth + 8) });
            var gutter = new TextBlock
            {
                Text = (index + 1).ToString(), FontFamily = Mono, FontSize = 12, Opacity = 0.45, TextAlignment = TextAlignment.Right,
                Margin = new Thickness(0, 0, 8, 0), IsHitTestVisible = false,
            };
            AutomationProperties.SetAccessibilityView(gutter, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
            grid.Children.Add(gutter);
        }
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var block = new TextBlock
        {
            FontFamily = Mono, FontSize = 12, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, LineHeight = LineHeight,
        };
        var spans = index < text.LineSpans.Length ? text.LineSpans[index] : null;
        if (line.Length == 0) block.Text = " ";
        else if (spans == null) block.Inlines.Add(new Run { Text = line });
        else
        {
            var at = 0;
            foreach (var span in spans)
            {
                if (span.Location > at) block.Inlines.Add(new Run { Text = line[at..span.Location] });
                var end = Math.Min(span.End, line.Length);
                if (end > span.Location)
                    block.Inlines.Add(new Run { Text = line[span.Location..end], Foreground = palette.For(span.Kind) });
                at = Math.Max(at, end);
            }
            if (at < line.Length) block.Inlines.Add(new Run { Text = line[at..] });
        }
        Grid.SetColumn(block, numbered ? 1 : 0);
        grid.Children.Add(block);
        grid.Tag = block;
        return grid;
    }

    // MARK: rendered Markdown

    private void MountRendered(LoadedText text)
    {
        markdown = new MarkdownView(palette, AskAboutLink);
        var blocks = text.Blocks ?? [];
        var plans = markdown.Plans(blocks);
        var counted = new MarkdownView(palette, _ => { });
        // count what the whole document holds (not only what is mounted) for the state, by building it once without showing it
        for (var i = 0; i < blocks.Count; i++) counted.Build(blocks[i], plans[i]);
        markdownCounts = counted.Counts;

        repeater = new ItemsRepeater
        {
            Layout = new StackLayout(),
            ItemsSource = Enumerable.Range(0, blocks.Count).ToList(),
            ItemTemplate = new RowFactory(index => markdown!.Build(blocks[index], plans[index])),
        };
        scroll = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Content = repeater, Padding = new Thickness(2, 0, 12, 0),
        };
        AutomationProperties.SetAutomationId(scroll, "preview.text.rendered");
        AutomationProperties.SetName(scroll, "Rendered " + entry.Name);
        host.Children.Add(scroll);
        if (restoreOffset >= 0)
        {
            var offset = restoreOffset;
            restoreOffset = -1;
            scroll.Loaded += (_, _) => scroll.ChangeView(null, offset, null, true);
        }
    }

    private MarkdownCounts markdownCounts = new();

    // MARK: Markdown links

    private void AskAboutLink(Uri uri) => _ = AskAsync(uri);

    private async Task AskAsync(Uri uri)
    {
        if (window.Root?.XamlRoot is not { } xamlRoot || linkDialog != null) return;
        asked.Add(uri.ToString());
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root.ActualTheme,
            Title = "Open this link?",
            Content = new TextBlock { Text = uri.ToString(), TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true },
            PrimaryButtonText = "Open in browser", SecondaryButtonText = "Copy link", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close,
        };
        AutomationProperties.SetAutomationId(dialog, "dialog");
        linkDialog = dialog;
        ContentDialogResult result;
        try { result = await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException) { linkDialog = null; return; } // another dialog is already up
        linkDialog = null;
        var answer = forcedAnswer ?? result switch { ContentDialogResult.Primary => "open", ContentDialogResult.Secondary => "copy", _ => "cancel" };
        forcedAnswer = null;
        lastLink = $"{answer}:{uri}";
        if (disposed) return;
        var e2e = window.Services.Environment.IsE2E;
        if (answer == "open" && !e2e) _ = Windows.System.Launcher.LaunchUriAsync(uri);
        else if (answer == "copy" && !e2e)
        {
            var package = new Windows.ApplicationModel.DataTransfer.DataPackage();
            package.SetText(uri.ToString());
            Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(package);
        }
    }

    /// <summary>For tests: answers the link question that is up (open, copy or cancel) without a click; nothing is launched under e2e.</summary>
    public bool AnswerLink(string answer)
    {
        if (linkDialog == null) return false;
        forcedAnswer = answer;
        linkDialog.Hide();
        return true;
    }

    /// <summary>For tests: what a click on the first offered link of the document does — it asks.</summary>
    public bool ClickFirstLink()
    {
        var uri = loaded?.Blocks is { } blocks ? FirstOffered(blocks) : null;
        if (uri == null || !Rendered) return false;
        AskAboutLink(uri);
        return true;
    }

    private static Uri? FirstOffered(IEnumerable<MarkdownBlock> blocks)
    {
        foreach (var block in blocks)
        {
            Uri? found = block switch
            {
                MarkdownBlock.Paragraph p => FromInlines(p.Inlines),
                MarkdownBlock.Heading h => FromInlines(h.Inlines),
                MarkdownBlock.Quote q => FirstOffered(q.Blocks),
                MarkdownBlock.List l => FirstOffered(l.Items.SelectMany(i => i.Blocks)),
                _ => null,
            };
            if (found != null) return found;
        }
        return null;
    }

    private static Uri? FromInlines(IEnumerable<MarkdownInline> inlines) =>
        inlines.Select(i => i.Link == null ? null : MarkdownLinks.Offered(i.Link)).FirstOrDefault(u => u != null);

    // MARK: switching

    private void OnSettingChanged()
    {
        if (disposed || loaded == null || !IsMarkdown) return;
        restoreOffset = -1;
        Mount();
    }

    public void ToggleMarkdown()
    {
        if (!IsMarkdown) return;
        TextStore.Set(window.Services, new PreviewTextSettings(!ShowsSource));
    }

    // MARK: find

    private void BuildFindBar()
    {
        findBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        for (var i = 0; i < 4; i++) findBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        findBar.ColumnSpacing = 2;
        findBar.Margin = new Thickness(0, 0, 0, 4);
        findBar.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(findBar, "preview.text.findbar");

        findBox.PlaceholderText = "Find in text";
        findBox.FontSize = 13;
        AutomationProperties.SetAutomationId(findBox, "preview.text.find");
        AutomationProperties.SetName(findBox, "Find in text");
        findBox.TextChanged += (_, _) => { findQuery = findBox.Text; RunFind(true); };
        findBox.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter)
            {
                var shift = (Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift) & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;
                Step(shift ? -1 : 1);
                e.Handled = true;
            }
            else if (e.Key == VirtualKey.Escape) { CloseFind(); e.Handled = true; }
        };
        findBar.Children.Add(findBox);

        findCount.VerticalAlignment = VerticalAlignment.Center;
        findCount.FontSize = 12;
        findCount.Opacity = 0.7;
        findCount.Margin = new Thickness(6, 0, 6, 0);
        AutomationProperties.SetAutomationId(findCount, "preview.text.find-count");
        Grid.SetColumn(findCount, 1);
        findBar.Children.Add(findCount);

        FindButton(2, "", "Previous match", "preview.text.find-previous", () => Step(-1));
        FindButton(3, "", "Next match", "preview.text.find-next", () => Step(1));
        FindButton(4, "", "Close find", "preview.text.find-close", CloseFind);
    }

    private void FindButton(int column, string glyph, string name, string id, Action run)
    {
        var button = new Button
        {
            Content = new FontIcon { Glyph = glyph, FontSize = 12 }, Padding = new Thickness(7, 5, 7, 5),
            Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
        };
        ToolTipService.SetToolTip(button, name);
        AutomationProperties.SetName(button, name);
        AutomationProperties.SetAutomationId(button, id);
        button.Click += (_, _) => run();
        Grid.SetColumn(button, column);
        findBar.Children.Add(button);
    }

    public void OpenFind()
    {
        if (loaded is not { Failure: null, Content: TextDecoding.Content.Text }) return;
        findOpen = true;
        // the rendered view is made of many separate blocks: Find reads the text, so it goes to the source
        if (Rendered) TextStore.Set(window.Services, new PreviewTextSettings(true));
        findBar.Visibility = Visibility.Visible;
        findBox.Focus(FocusState.Programmatic);
        findBox.SelectAll();
    }

    private void CloseFind()
    {
        findOpen = false;
        findBar.Visibility = Visibility.Collapsed;
        matches.Clear();
        current = -1;
        foreach (var index in mounted.Keys.ToList()) ApplyHighlights(index);
        window.FocusActivePane?.Invoke();
    }

    /// <summary>Searches the lines (case-insensitive) off the UI thread; the first 5,000 matches are kept.</summary>
    private void RunFind(bool scrollToFirst)
    {
        findCancel.Cancel();
        findCancel = new CancellationTokenSource();
        var token = findCancel.Token;
        var query = findQuery;
        var lines = loaded?.Model.Lines;
        if (lines == null) return;
        _ = SearchAsync();

        async Task SearchAsync()
        {
            var found = await Task.Run(() =>
            {
                var list = new List<(int, int, int)>();
                var capped = false;
                if (query.Length == 0) return (list, capped);
                for (var i = 0; i < lines.Count && !capped; i++)
                {
                    token.ThrowIfCancellationRequested();
                    var at = 0;
                    while (at <= lines[i].Length - query.Length && (at = lines[i].IndexOf(query, at, StringComparison.OrdinalIgnoreCase)) >= 0)
                    {
                        list.Add((i, at, query.Length));
                        at += Math.Max(1, query.Length);
                        if (list.Count >= FindLimit) { capped = true; break; }
                    }
                }
                return (list, capped);
            }, token).ContinueWith(t => t.IsCompletedSuccessfully ? t.Result : default, TaskScheduler.Default);
            if (token.IsCancellationRequested || disposed || found.Item1 == null) return;
            matches.Clear();
            matches.AddRange(found.Item1);
            findCapped = found.Item2;
            current = matches.Count == 0 ? -1 : 0;
            foreach (var index in mounted.Keys.ToList()) ApplyHighlights(index);
            UpdateCount();
            if (scrollToFirst && current >= 0) ScrollToCurrent();
        }
    }

    private const int FindLimit = 5_000;

    /// <summary>For tests: types into the find box (the real keys need the window in front) and optionally steps to the next / previous match.</summary>
    public void E2EFind(string? query, int step)
    {
        if (query != null) { OpenFind(); findBox.Text = query; findQuery = query; RunFind(true); }
        if (step != 0) Step(step);
    }

    private void Step(int direction)
    {
        if (matches.Count == 0) return;
        var before = current;
        current = (current + direction + matches.Count) % matches.Count;
        if (before >= 0) ApplyHighlights(matches[before].Line);
        ApplyHighlights(matches[current].Line);
        UpdateCount();
        ScrollToCurrent();
    }

    private void UpdateCount()
    {
        findCount.Text = findQuery.Length == 0 ? "" : matches.Count == 0 ? "No matches" : $"{current + 1} of {matches.Count:N0}{(findCapped ? "+" : "")}";
    }

    private void ScrollToCurrent()
    {
        if (current < 0 || repeater == null) return;
        var line = matches[current].Line;
        try { repeater.GetOrCreateElement(line).StartBringIntoView(new BringIntoViewOptions { VerticalAlignmentRatio = 0.35, AnimationDesired = false }); }
        catch (Exception) { }
    }

    private void ApplyHighlights(int index)
    {
        if (!mounted.TryGetValue(index, out var block)) return;
        block.TextHighlighters.Clear();
        if (!findOpen || matches.Count == 0) return;
        // matches are in line order: find this line's by binary search
        var low = 0;
        var high = matches.Count;
        while (low < high)
        {
            var middle = (low + high) / 2;
            if (matches[middle].Line < index) low = middle + 1; else high = middle;
        }
        TextHighlighter? normal = null, chosen = null;
        for (var i = low; i < matches.Count && matches[i].Line == index; i++)
        {
            var range = new Microsoft.UI.Xaml.Documents.TextRange { StartIndex = matches[i].Start, Length = matches[i].Length };
            if (i == current) (chosen ??= new TextHighlighter { Background = palette.CurrentHighlight }).Ranges.Add(range);
            else (normal ??= new TextHighlighter { Background = palette.Highlight }).Ranges.Add(range);
        }
        if (normal != null) block.TextHighlighters.Add(normal);
        if (chosen != null) block.TextHighlighters.Add(chosen);
    }

    // MARK: test state

    public object? TestState
    {
        get
        {
            var text = loaded;
            var model = text?.Model;
            return new
            {
                state, kind = text?.Kind.Type.ToString().ToLowerInvariant(), language = text?.Kind.Language.ToString().ToLowerInvariant(), label = text?.Kind.Label,
                mode = text == null ? null : Rendered ? "rendered" : IsMarkdown ? "source" : text.Kind.Type == TextKindType.Code ? "code" : "plain",
                encoding = model == null ? null : TextDecoding.Name(model.Encoding),
                lines = model?.LineCount, shownLines = model?.ShownLines, truncated = model?.IsTruncated, byteLimited = model?.ByteLimited,
                lineLimited = model?.LineLimited, linesCut = model?.LinesCut,
                note = note.Visibility == Visibility.Visible ? note.Text : null,
                message = message.Visibility == Visibility.Visible ? message.Text : null,
                @string = model == null ? null : Clip(model.Text, 6_000),
                gutter = new { visible = gutterDigits > 0 && !Rendered && state == "ready", digits = gutterDigits },
                tokens = text == null ? null : Tokens(text),
                markdown = Rendered ? markdownCounts.ToState(text?.MarkdownCut == true) : null,
                find = new
                {
                    open = findOpen, query = findQuery, count = matches.Count, current = current + 1, capped = findCapped,
                    shown = findBar.Visibility == Visibility.Visible, label = findCount.Text,
                    highlighted = mounted.Values.Sum(b => b.TextHighlighters.Sum(h => h.Ranges.Count)),
                },
                lastLink, asked = asked.ToArray(), linkQuestionOpen = linkDialog != null,
                scrollOffset = scroll?.VerticalOffset ?? 0, mounted = mounted.Count,
            };
        }
    }

    private static string Clip(string text, int length) => text.Length <= length ? text : text[..length];

    private static Dictionary<string, int> Tokens(LoadedText text)
    {
        var counts = new Dictionary<string, int>();
        foreach (var spans in text.LineSpans)
            if (spans != null)
                foreach (var span in spans)
                {
                    var key = span.Kind.ToString().ToLowerInvariant();
                    counts[key] = counts.GetValueOrDefault(key) + 1;
                }
        return counts;
    }
}

/// <summary>Makes the element of an <see cref="ItemsRepeater"/> item from code: the item is its number.</summary>
internal sealed class RowFactory(Func<int, UIElement> make) : IElementFactory
{
    public UIElement GetElement(ElementFactoryGetArgs args) => make(args.Data is int index ? index : 0);
    public void RecycleElement(ElementFactoryRecycleArgs args) { }
}
