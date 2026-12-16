using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewSheet;

/// <summary>
/// A spreadsheet in the pane (w_35): a read-only grid. Column letters are a header strip above a virtualised list of rows (only the
/// rows on screen exist); each row carries its row number in a gutter that stays put while the grid scrolls sideways (a shared
/// transform, moved by the list's own scroll viewer). A workbook's sheets are tabs under the grid, a sheet with formulas gets a
/// Values / Formulas switch, and a limit says "Showing the first N rows". Nothing is ever calculated or run.
/// </summary>
internal sealed class SheetRenderer : IPreviewRenderer
{
    private const double RowHeight = 24, HeaderHeight = 24;

    private readonly WindowContext window;
    private readonly Grid root = new();
    private readonly Grid gridArea = new();
    private readonly Canvas header = new() { Height = HeaderHeight };
    private readonly ListView list = new();
    private readonly TextBlock message = new(), status = new();
    private readonly StackPanel tabs = new() { Orientation = Orientation.Horizontal, Spacing = 2 };
    private readonly ScrollViewer tabScroll = new();
    private readonly StackPanel modeBar = new() { Orientation = Orientation.Horizontal, Spacing = 2, Visibility = Visibility.Collapsed };
    private readonly RadioButton valuesButton = new(), formulasButton = new();
    private readonly TranslateTransform headerShift = new(), gutterShift = new();
    private readonly HashSet<int> mounted = [];
    private FileEntry entry;
    private SheetFormat? format;
    private SheetWorkbook? book;
    private SheetTable? table;
    private CancellationTokenSource cancel = new(), sheetCancel = new();
    private double[] widths = [];
    private double gutterWidth = 32;
    private int activeSheet;
    private bool showFormulas, disposed, switching;
    private string state = "loading", messageText = "";
    private double restoreOffset = -1;
    private ScrollViewer? scroll;
    private bool headerRowBold;

    private static readonly DataTemplate RowTemplate = (DataTemplate)XamlReader.Load(
        "<DataTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'>" +
        "<Border BorderThickness='0,0,0,1' BorderBrush='{ThemeResource DividerStrokeColorDefaultBrush}' Height='24'><Canvas/></Border></DataTemplate>");

    public SheetRenderer(WindowContext window, FileEntry entry)
    {
        this.window = window;
        this.entry = entry;
        format = SheetFormats.ForExtension(entry.Extension);
        SheetLoading.RendererMade();
        AutomationProperties.SetAutomationId(root, "preview.sheet");
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        // the grid: letters above, rows below
        gridArea.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        gridArea.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        var headerClip = new Border { Child = header, Height = HeaderHeight, BorderThickness = new Thickness(0, 0, 0, 1) };
        headerClip.BorderBrush = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"];
        headerClip.Clip = null;
        header.RenderTransform = headerShift;
        AutomationProperties.SetAutomationId(header, "preview.sheet.header");
        gridArea.Children.Add(headerClip);

        list.SelectionMode = ListViewSelectionMode.None;
        list.IsTabStop = false;
        list.ItemTemplate = RowTemplate;
        list.ItemsPanel = (ItemsPanelTemplate)XamlReader.Load(
            "<ItemsPanelTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'><ItemsStackPanel/></ItemsPanelTemplate>");
        list.ItemContainerStyle = (Style)XamlReader.Load(
            "<Style xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='ListViewItem'>" +
            "<Setter Property='Padding' Value='0'/><Setter Property='MinHeight' Value='24'/><Setter Property='MinWidth' Value='0'/>" +
            "<Setter Property='IsTabStop' Value='False'/><Setter Property='IsHitTestVisible' Value='True'/></Style>");
        ScrollViewer.SetHorizontalScrollBarVisibility(list, ScrollBarVisibility.Auto);
        ScrollViewer.SetHorizontalScrollMode(list, ScrollMode.Enabled);
        ScrollViewer.SetVerticalScrollBarVisibility(list, ScrollBarVisibility.Auto);
        list.ContainerContentChanging += OnContainer;
        list.Loaded += (_, _) => HookScroll();
        AutomationProperties.SetAutomationId(list, "preview.sheet.table");
        AutomationProperties.SetName(list, "Spreadsheet of " + entry.Name);
        Grid.SetRow(list, 1);
        gridArea.Children.Add(list);

        message.TextWrapping = TextWrapping.Wrap;
        message.TextAlignment = TextAlignment.Center;
        message.HorizontalAlignment = HorizontalAlignment.Center;
        message.VerticalAlignment = VerticalAlignment.Center;
        message.Margin = new Thickness(16);
        message.Opacity = 0.7;
        message.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(message, "preview.message");
        gridArea.Children.Add(message);
        Grid.SetRowSpan(message, 2);
        root.Children.Add(gridArea);

        // sheet tabs
        tabScroll.Content = tabs;
        tabScroll.HorizontalScrollBarVisibility = ScrollBarVisibility.Auto;
        tabScroll.VerticalScrollBarVisibility = ScrollBarVisibility.Disabled;
        tabScroll.HorizontalScrollMode = ScrollMode.Auto;
        tabScroll.Visibility = Visibility.Collapsed;
        tabScroll.Margin = new Thickness(0, 4, 0, 0);
        AutomationProperties.SetAutomationId(tabs, "preview.sheet.tabs");
        Grid.SetRow(tabScroll, 1);
        root.Children.Add(tabScroll);

        // footer: the status line and the Values / Formulas switch
        var footer = new Grid { Margin = new Thickness(0, 4, 0, 0) };
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        status.FontSize = 12;
        status.Opacity = 0.7;
        status.TextWrapping = TextWrapping.Wrap;
        status.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetAutomationId(status, "preview.sheet.status");
        footer.Children.Add(status);
        MakeMode(valuesButton, "Values", "preview.sheet.mode.values", false);
        MakeMode(formulasButton, "Formulas", "preview.sheet.mode.formulas", true);
        valuesButton.IsChecked = true;
        modeBar.Children.Add(valuesButton);
        modeBar.Children.Add(formulasButton);
        Grid.SetColumn(modeBar, 1);
        footer.Children.Add(modeBar);
        Grid.SetRow(footer, 2);
        root.Children.Add(footer);

        Load();
    }

    public FrameworkElement Element => root;

    private void MakeMode(RadioButton button, string text, string id, bool formulas)
    {
        button.Content = text;
        button.GroupName = "preview-sheet-mode";
        button.MinWidth = 0;
        button.Padding = new Thickness(6, 2, 6, 2);
        AutomationProperties.SetAutomationId(button, id);
        AutomationProperties.SetName(button, text);
        button.Checked += (_, _) => { if (!switching) SetFormulas(formulas); };
    }

    // MARK: loading

    private void Load()
    {
        cancel.Cancel();
        cancel = new CancellationTokenSource();
        sheetCancel.Cancel();
        var token = cancel.Token;
        var asked = entry;
        state = "loading";
        if (format is not { } kind) { Fail(SheetErrorKind.Unsupported); return; }
        if (!kind.IsReadable()) { Fail(SheetErrorKind.Unsupported, "unsupported"); return; }
        _ = RunAsync();

        async Task RunAsync()
        {
            try
            {
                var opened = await SheetLoading.OpenAsync(asked, kind, token);
                if (token.IsCancellationRequested || disposed) { opened.Dispose(); return; }
                var old = book;
                book = opened;
                old?.Dispose();
                activeSheet = Math.Clamp(activeSheet, 0, Math.Max(0, opened.SheetNames.Count - 1));
                BuildTabs();
                await LoadSheet(activeSheet);
            }
            catch (OperationCanceledException) { }
            catch (Exception) when (token.IsCancellationRequested || disposed) { }
            catch (SheetException error) { Fail(error.Kind); }
            catch (Exception failure)
            {
                window.Services.Log.Write($"preview sheet failed: {failure.Message}");
                Fail(SheetErrorKind.Unreadable);
            }
        }
    }

    private async Task LoadSheet(int index)
    {
        sheetCancel.Cancel();
        sheetCancel = new CancellationTokenSource();
        var token = sheetCancel.Token;
        var current = book;
        if (current == null) return;
        try
        {
            var read = await SheetLoading.TableAsync(current, index, token);
            if (token.IsCancellationRequested || disposed) return;
            activeSheet = index;
            SheetLoading.Learn(entry, current); // the delimiter is known only once the text has been read
            Show(read);
        }
        catch (OperationCanceledException) { }
        catch (Exception) when (token.IsCancellationRequested || disposed) { }
        catch (SheetException error) { Fail(error.Kind); }
        catch (Exception failure)
        {
            window.Services.Log.Write($"preview sheet failed: {failure.Message}");
            Fail(SheetErrorKind.Unreadable);
        }
    }

    private void Fail(SheetErrorKind kind, string? name = null)
    {
        state = name ?? "failed";
        messageText = SheetText.Message(kind);
        table = null;
        list.ItemsSource = null;
        header.Children.Clear();
        mounted.Clear();
        list.Visibility = Visibility.Collapsed;
        header.Visibility = Visibility.Collapsed;
        tabScroll.Visibility = Visibility.Collapsed;
        modeBar.Visibility = Visibility.Collapsed;
        message.Text = messageText;
        message.Visibility = Visibility.Visible;
        status.Text = "";
        // nothing here can take the keyboard, but a renderer that gives up hands it back to the file list
        window.FocusActivePane?.Invoke();
    }

    private void Show(SheetTable read)
    {
        table = read;
        state = read.IsEmpty && read.Truncation == SheetTruncation.None ? "loaded" : "loaded";
        message.Visibility = Visibility.Collapsed;
        list.Visibility = Visibility.Visible;
        header.Visibility = Visibility.Visible;
        headerRowBold = read.FirstRowLooksLikeHeader;
        if (!read.HasFormulas) showFormulas = false;
        modeBar.Visibility = read.HasFormulas ? Visibility.Visible : Visibility.Collapsed;
        SetModeChecked();
        Rebuild();
        status.Text = SheetText.Status(read);
        AutomationProperties.SetName(status, status.Text);
    }

    private void SetFormulas(bool on)
    {
        if (table == null || showFormulas == on) return;
        showFormulas = on;
        Rebuild();
    }

    private void SetModeChecked()
    {
        switching = true;
        valuesButton.IsChecked = !showFormulas;
        formulasButton.IsChecked = showFormulas;
        switching = false;
    }

    /// <summary>Lays the grid out again for the table: the widths (a formula is wider than its value), the letters, the rows.</summary>
    private void Rebuild()
    {
        if (table is not { } t) return;
        var offset = restoreOffset >= 0 ? restoreOffset : -1;
        restoreOffset = -1;
        widths = SheetLayout.ColumnWidths(t, showFormulas);
        gutterWidth = SheetLayout.GutterWidth(t.RowCount);
        mounted.Clear();

        header.Children.Clear();
        var corner = new Border { Width = gutterWidth, Height = HeaderHeight, RenderTransform = gutterShift };
        corner.Background = (Brush)Application.Current.Resources["LayerFillColorDefaultBrush"];
        Canvas.SetLeft(corner, 0);
        header.Children.Add(corner);
        var x = gutterWidth;
        for (var c = 0; c < widths.Length; c++)
        {
            var letters = new TextBlock
            {
                Text = SheetColumns.Letters(c), Width = widths[c], TextAlignment = TextAlignment.Center, FontSize = 11, Opacity = 0.75,
                VerticalAlignment = VerticalAlignment.Center, FontWeight = FontWeights.SemiBold,
            };
            AutomationProperties.SetAutomationId(letters, "column:c" + c);
            AutomationProperties.SetName(letters, "Column " + SheetColumns.Letters(c));
            Canvas.SetLeft(letters, x);
            Canvas.SetTop(letters, 4);
            header.Children.Add(letters);
            x += widths[c];
        }
        header.Width = x;
        list.ItemsSource = Enumerable.Range(0, t.RowCount).ToList();
        if (offset >= 0) list.DispatcherQueue.TryEnqueue(() => scroll?.ChangeView(null, offset, null, true));
        else list.DispatcherQueue.TryEnqueue(() => scroll?.ChangeView(0, 0, null, true));
        if (ReferenceEquals(scroll, null)) HookScroll();
        else Shift(scroll.HorizontalOffset);
    }

    private void HookScroll()
    {
        if (scroll != null || FindScroll(list) is not { } found) return;
        scroll = found;
        scroll.ViewChanged += (_, _) => Shift(scroll.HorizontalOffset);
    }

    private static ScrollViewer? FindScroll(DependencyObject parent)
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(parent); i++)
        {
            var child = VisualTreeHelper.GetChild(parent, i);
            if (child is ScrollViewer viewer) return viewer;
            if (FindScroll(child) is { } deeper) return deeper;
        }
        return null;
    }

    /// <summary>The gutters stay put while the cells and the letters scroll sideways.</summary>
    private void Shift(double horizontalOffset)
    {
        headerShift.X = -horizontalOffset;
        gutterShift.X = horizontalOffset;
    }

    // MARK: tabs

    private void BuildTabs()
    {
        tabs.Children.Clear();
        var names = book?.SheetNames ?? [];
        tabScroll.Visibility = names.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        for (var i = 0; i < names.Count; i++)
        {
            var index = i;
            var tab = new RadioButton
            {
                Content = names[i], GroupName = "preview-sheet-tabs", MinWidth = 0, Padding = new Thickness(8, 2, 8, 2), IsChecked = i == activeSheet,
            };
            AutomationProperties.SetAutomationId(tab, "preview.sheet.tab:" + i);
            AutomationProperties.SetName(tab, names[i]);
            tab.Checked += (_, _) => { if (!switching) SelectSheet(index); };
            tabs.Children.Add(tab);
        }
    }

    public void SelectSheet(int index)
    {
        if (book == null || index == activeSheet && table != null || index < 0 || index >= book.SheetNames.Count) return;
        activeSheet = index;
        showFormulas = false;
        SetModeChecked();
        switching = true;
        for (var i = 0; i < tabs.Children.Count; i++) ((RadioButton)tabs.Children[i]).IsChecked = i == index;
        switching = false;
        _ = LoadSheet(index);
    }

    public void SelectMode(bool formulas)
    {
        if (table is not { HasFormulas: true }) return;
        showFormulas = formulas;
        SetModeChecked();
        Rebuild();
    }

    // MARK: rows

    private void OnContainer(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.InRecycleQueue)
        {
            if (args.ItemContainer.Tag is int old) mounted.Remove(old);
            args.ItemContainer.Tag = null;
            return;
        }
        if (table is not { } t || args.Item is not int row) return;
        if (args.ItemContainer.ContentTemplateRoot is not Border { Child: Canvas canvas }) return;
        if (args.ItemContainer.Tag is int previous) mounted.Remove(previous);
        args.ItemContainer.Tag = row;
        mounted.Add(row);
        Fill(canvas, t, row);
        args.Handled = true;
    }

    private void Fill(Canvas canvas, SheetTable t, int row)
    {
        canvas.Children.Clear();
        canvas.Height = RowHeight;
        canvas.Width = gutterWidth + widths.Sum();
        var gutter = new TextBlock
        {
            Text = (row + 1).ToString(), Width = gutterWidth, TextAlignment = TextAlignment.Right, FontSize = 11, Opacity = 0.65,
            Padding = new Thickness(0, 0, 8, 0), RenderTransform = gutterShift,
        };
        gutter.Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
        AutomationProperties.SetAutomationId(gutter, "preview.sheet.row:" + (row + 1));
        Canvas.SetTop(gutter, 4);
        // the gutter sits over the cells that slide beneath it
        var back = new Border { Width = gutterWidth, Height = RowHeight, RenderTransform = gutterShift };
        back.Background = (Brush)Application.Current.Resources["LayerFillColorDefaultBrush"];
        var cells = t.Rows[row];
        var x = gutterWidth;
        var bold = row == 0 && headerRowBold;
        for (var c = 0; c < widths.Length; c++)
        {
            var width = widths[c];
            var text = c < cells.Length || showFormulas ? t.Text(row, c, showFormulas) : "";
            if (text.Length > 0)
            {
                var numeric = t.IsNumeric(row, c, showFormulas);
                var block = new TextBlock
                {
                    Text = SheetLayout.SingleLine(text), Width = Math.Max(1, width - 12), FontSize = 12, MaxLines = 1,
                    TextTrimming = TextTrimming.CharacterEllipsis, TextWrapping = TextWrapping.NoWrap,
                    TextAlignment = numeric ? TextAlignment.Right : TextAlignment.Left, FontWeight = bold ? FontWeights.Bold : FontWeights.Normal,
                };
                AutomationProperties.SetAutomationId(block, "preview.sheet.cell:" + SheetColumns.Letters(c) + (row + 1));
                if (text.Length > 24) ToolTipService.SetToolTip(block, text.Length > 600 ? text[..600] + "…" : text);
                Canvas.SetLeft(block, x + 6);
                Canvas.SetTop(block, 4);
                canvas.Children.Add(block);
            }
            x += width;
        }
        canvas.Children.Add(back);
        canvas.Children.Add(gutter);
    }

    // MARK: lifetime

    public bool Update(FileEntry changed)
    {
        // the same file saved again: read it again, keep the sheet, the scroll position and the switch
        entry = changed;
        restoreOffset = scroll?.VerticalOffset ?? -1;
        Load();
        return true;
    }

    public object? TestState
    {
        get
        {
            var t = table;
            var firstRows = new List<List<string>>();
            if (t != null)
                for (var r = 0; r < Math.Min(12, t.RowCount); r++)
                    firstRows.Add(Enumerable.Range(0, Math.Min(12, t.ColumnCount)).Select(c => t.Text(r, c, showFormulas)).ToList());
            var visible = mounted.OrderBy(x => x).Take(60).Select(x => x + 1).ToList();
            return new
            {
                state,
                format = format?.ToString().ToLowerInvariant(),
                sheets = book?.SheetNames,
                activeSheet,
                activeSheetName = book != null && activeSheet < book.SheetNames.Count ? book.SheetNames[activeSheet] : null,
                tabsShown = tabScroll.Visibility == Visibility.Visible,
                rows = t?.RowCount,
                columns = t?.ColumnCount,
                headerRow = t != null && headerRowBold,
                status = status.Text,
                truncatedRows = t?.Truncation.HasFlag(SheetTruncation.Rows),
                truncatedColumns = t?.Truncation.HasFlag(SheetTruncation.Columns),
                formulasAvailable = t?.HasFormulas ?? false,
                showFormulas,
                columnLetters = t == null ? [] : Enumerable.Range(0, Math.Min(12, t.ColumnCount)).Select(SheetColumns.Letters).ToList(),
                firstRows,
                lastRow = t is { RowCount: > 0 } ? t.Rows[^1].Select(c => c.Text).ToList() : null,
                mountedRows = mounted.Count,
                visibleRowNumbers = visible,
                gutterWidth = t == null ? 0 : gutterWidth,
                columnWidths = widths.Take(12).ToList(),
                numericRight = t == null ? null : Enumerable.Range(0, Math.Min(12, t.ColumnCount)).Select(c => t.RowCount > 1 && t.IsNumeric(1, c, showFormulas)).ToList(),
                delimiter = book?.Delimiter is { } d ? SheetText.DelimiterName(d) : null,
                encoding = book?.Encoding is { } e ? SheetTextDecoding.Name(e) : null,
                message = message.Visibility == Visibility.Visible ? messageText : null,
            };
        }
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        cancel.Cancel();
        sheetCancel.Cancel();
        SheetLoading.RendererLet();
        list.ItemsSource = null;
        mounted.Clear();
        var old = book;
        book = null;
        // a parse may still be running on a worker: the workbook's own lock makes this wait for it
        if (old != null) _ = Task.Run(old.Dispose);
    }
}
