using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.System;

namespace SuperExplorer.App.Features.PreviewPdf;

/// <summary>
/// A PDF in the pane: its pages in one scrolling column (only the pages near the view exist), a page bar ("Page 2 of 12", previous /
/// next, zoom, fit), Find with a match count and, for a locked file, a password box. Windows.Data.Pdf draws the pages — bitmaps, nothing
/// else runs; this app's own reader finds the links (laid over the page as plain buttons) and the text. A link opens only when it is a
/// plain web address AND the user clicks it (<see cref="PdfLinkOpener"/>); everything else a document can hang on a link is counted and
/// does nothing. The password is typed into a box, handed to the open and dropped: it is never kept, logged or put in the test state.
/// </summary>
internal sealed class PdfRenderer : IPreviewRenderer, IPreviewZoomable
{
    private const double PageMargin = 10;
    private const double PageGap = 8;

    private sealed class PageView : Grid
    {
        public int Index = -1;
        public readonly Image Picture = new() { Stretch = Stretch.Fill };
        public readonly Grid Overlay = new();
        public CancellationTokenSource? Work;
        public int RenderedPixels;
        public int LinksFor = -1;
    }

    private sealed class Factory(PdfRenderer owner) : IElementFactory
    {
        private readonly Stack<PageView> pool = new();

        public UIElement GetElement(ElementFactoryGetArgs args)
        {
            var view = pool.Count > 0 ? pool.Pop() : owner.NewPage();
            owner.Attach(view, Convert.ToInt32(args.Data));
            return view;
        }

        public void RecycleElement(ElementFactoryRecycleArgs args)
        {
            if (args.Element is not PageView view) return;
            owner.Detach(view);
            pool.Push(view);
        }
    }

    private readonly WindowContext window;
    private readonly Grid root = new();
    private readonly Grid findBar = new();
    private readonly TextBox findField = new();
    private readonly TextBlock findCount = new();
    private readonly Button findPrevious, findNext;
    private readonly Grid body = new();
    private readonly ScrollViewer scroll = new();
    private readonly ItemsRepeater repeater = new();
    private readonly TextBlock message = new();
    private readonly StackPanel lockPanel = new();
    private readonly PasswordBox passwordBox = new();
    private readonly TextBlock lockError = new();
    private readonly TextBlock pageLabel = new();
    private readonly Button previousPage, nextPage, fit, zoomOut, zoomIn;
    private readonly DispatcherQueueTimerHolder timers = new();
    private readonly HashSet<PageView> realized = [];
    private readonly Dictionary<int, (double Width, double Height)> known = [];
    private readonly PdfFindState find = new();
    private readonly object findLock = new();
    private readonly List<PdfMatch> matches = [];

    private FileEntry entry;
    private CancellationTokenSource loading = new();
    private CancellationTokenSource? searching;
    private PdfOpened? opened;
    private string state = "loading";
    private string? error, lockText;
    private int pageCount, currentPage = 1, passes;
    private double? percent; // null = Fit
    private bool disposed, findUpdateQueued, textUnavailable;

    public PdfRenderer(WindowContext window, FileEntry entry)
    {
        this.window = window;
        this.entry = entry;
        PdfLoading.RendererMade();

        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        AutomationProperties.SetAutomationId(root, "preview.pdf");

        // find bar (hidden until Find is asked for)
        findBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        for (var i = 0; i < 4; i++) findBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        findBar.ColumnSpacing = 2;
        findBar.Margin = new Thickness(0, 0, 0, 4);
        findBar.Visibility = Visibility.Collapsed;
        findField.PlaceholderText = "Find in PDF";
        findField.MinWidth = 60;
        AutomationProperties.SetAutomationId(findField, "preview.pdf.find.field");
        AutomationProperties.SetName(findField, "Find in PDF");
        findField.TextChanged += (_, _) => timers.Debounce(findField.DispatcherQueue, 200, () => StartFind(findField.Text));
        findField.KeyDown += OnFindKey;
        findCount.VerticalAlignment = VerticalAlignment.Center;
        findCount.Opacity = 0.7;
        findCount.Margin = new Thickness(4, 0, 4, 0);
        findCount.FontSize = 12;
        AutomationProperties.SetAutomationId(findCount, "preview.pdf.find.count");
        findBar.Children.Add(findField);
        Grid.SetColumn(findCount, 1);
        findBar.Children.Add(findCount);
        findPrevious = Tool(findBar, 2, "", "Previous Match", "preview.pdf.find.previous", () => StepMatch(-1));
        findNext = Tool(findBar, 3, "", "Next Match", "preview.pdf.find.next", () => StepMatch(1));
        Tool(findBar, 4, "", "Close Find", "preview.pdf.find.close", CloseFind);
        root.Children.Add(findBar);

        // the pages
        repeater.ItemTemplate = new Factory(this);
        repeater.Layout = new StackLayout { Orientation = Orientation.Vertical, Spacing = PageGap };
        repeater.HorizontalAlignment = HorizontalAlignment.Center;
        repeater.Margin = new Thickness(PageMargin);
        scroll.Content = repeater;
        scroll.HorizontalScrollBarVisibility = ScrollBarVisibility.Auto;
        scroll.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        scroll.ZoomMode = ZoomMode.Disabled;
        scroll.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(scroll, "preview.pdf.pages");
        AutomationProperties.SetName(scroll, "PDF pages");
        scroll.SizeChanged += (_, _) => Relayout(rerender: false, debounced: true);
        scroll.ViewChanged += (_, _) => UpdateCurrentPage();
        scroll.PointerWheelChanged += OnWheel;
        body.Children.Add(scroll);

        message.TextWrapping = TextWrapping.Wrap;
        message.TextAlignment = TextAlignment.Center;
        message.HorizontalAlignment = HorizontalAlignment.Center;
        message.VerticalAlignment = VerticalAlignment.Center;
        message.Margin = new Thickness(16);
        message.Opacity = 0.7;
        message.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(message, "preview.message");
        body.Children.Add(message);

        BuildLockPanel();
        Grid.SetRow(body, 1);
        root.Children.Add(body);

        // the page bar
        var bar = new Grid { ColumnSpacing = 0, Margin = new Thickness(0, 4, 0, 0) };
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        for (var i = 0; i < 5; i++) bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        pageLabel.VerticalAlignment = VerticalAlignment.Center;
        pageLabel.Opacity = 0.7;
        pageLabel.TextTrimming = TextTrimming.CharacterEllipsis;
        AutomationProperties.SetAutomationId(pageLabel, "preview.pdf.page-label");
        bar.Children.Add(pageLabel);
        previousPage = Tool(bar, 1, "", "Previous Page", "preview.pdf.previous-page", () => GoToPage(currentPage - 1));
        nextPage = Tool(bar, 2, "", "Next Page", "preview.pdf.next-page", () => GoToPage(currentPage + 1));
        fit = Tool(bar, 3, "", "Zoom to Fit", "preview.pdf.fit", ZoomToFit);
        zoomOut = Tool(bar, 4, "", "Zoom Out", "preview.pdf.zoom-out", ZoomOut);
        zoomIn = Tool(bar, 5, "", "Zoom In", "preview.pdf.zoom-in", ZoomIn);
        Grid.SetRow(bar, 2);
        root.Children.Add(bar);

        UpdateBar();
        Load(null);
    }

    public FrameworkElement Element => root;
    public bool FindBarShown => findBar.Visibility == Visibility.Visible;
    public bool HasMatches { get { lock (findLock) return find.Count > 0; } }
    public bool IsLoaded => state == "loaded";
    public bool CanGoNext => IsLoaded && currentPage < pageCount;
    public bool CanGoPrevious => IsLoaded && currentPage > 1;

    private static Button Tool(Grid bar, int column, string glyph, string name, string id, Action run)
    {
        var button = new Button
        {
            Content = new FontIcon { Glyph = glyph, FontSize = 13 }, Padding = new Thickness(5, 4, 5, 4), MinWidth = 0, MinHeight = 0,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
        };
        ToolTipService.SetToolTip(button, name);
        AutomationProperties.SetName(button, name);
        AutomationProperties.SetAutomationId(button, id);
        button.Click += (_, _) => run();
        Grid.SetColumn(button, column);
        bar.Children.Add(button);
        return button;
    }

    private void BuildLockPanel()
    {
        lockPanel.HorizontalAlignment = HorizontalAlignment.Center;
        lockPanel.VerticalAlignment = VerticalAlignment.Center;
        lockPanel.Spacing = 8;
        lockPanel.Margin = new Thickness(16);
        lockPanel.Visibility = Visibility.Collapsed;
        lockPanel.Children.Add(new FontIcon { Glyph = "", FontSize = 28, HorizontalAlignment = HorizontalAlignment.Center, Opacity = 0.7 });
        var title = new TextBlock { Text = "This PDF is locked", HorizontalAlignment = HorizontalAlignment.Center, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
        AutomationProperties.SetAutomationId(title, "preview.pdf.locked");
        lockPanel.Children.Add(title);
        passwordBox.PlaceholderText = "Password";
        passwordBox.MinWidth = 160;
        passwordBox.MaxWidth = 240;
        AutomationProperties.SetAutomationId(passwordBox, "preview.pdf.password");
        AutomationProperties.SetName(passwordBox, "Password");
        passwordBox.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { Unlock(); e.Handled = true; } };
        lockPanel.Children.Add(passwordBox);
        var unlock = new Button { Content = "Unlock", HorizontalAlignment = HorizontalAlignment.Center };
        AutomationProperties.SetAutomationId(unlock, "preview.pdf.unlock");
        unlock.Click += (_, _) => Unlock();
        lockPanel.Children.Add(unlock);
        lockError.TextWrapping = TextWrapping.Wrap;
        lockError.TextAlignment = TextAlignment.Center;
        lockError.Foreground = new SolidColorBrush(Microsoft.UI.Colors.IndianRed);
        lockError.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(lockError, "preview.pdf.lock-error");
        lockPanel.Children.Add(lockError);
        body.Children.Add(lockPanel);
    }

    // MARK: loading

    private void Load(string? password)
    {
        loading.Cancel();
        loading = new CancellationTokenSource();
        var token = loading.Token;
        var asked = entry;
        _ = RunAsync();

        async Task RunAsync()
        {
            try
            {
                var result = await PdfLoading.OpenAsync(asked, password, token);
                password = null; // never kept
                if (token.IsCancellationRequested || disposed) { result.Dispose(); return; }
                switch (result.State)
                {
                    case PdfOpenState.Loaded: Show(result); break;
                    case PdfOpenState.Locked: ShowLocked(null); break;
                    case PdfOpenState.WrongPassword: ShowLocked("That password isn’t right."); break;
                    default: Fail(result.Failure); break;
                }
            }
            catch (OperationCanceledException) { }
            catch (Exception failure)
            {
                if (token.IsCancellationRequested || disposed) return;
                Fail(failure.Message);
            }
        }
    }

    private void Unlock()
    {
        var typed = passwordBox.Password;
        passwordBox.Password = ""; // out of the box at once; the string only lives until the open has started
        if (typed.Length == 0) return;
        lockError.Visibility = Visibility.Collapsed;
        Load(typed);
    }

    private void Release()
    {
        searching?.Cancel();
        var old = opened;
        opened = null;
        if (old != null) _ = Task.Run(old.Dispose); // its readers may be busy with a page: never wait for them on the UI thread
        foreach (var view in realized.ToList()) view.Work?.Cancel();
        repeater.ItemsSource = null;
        realized.Clear();
    }

    private void Show(PdfOpened result)
    {
        Release();
        opened = result;
        pageCount = result.PageCount;
        known.Clear();
        known[0] = result.FirstPage;
        state = "loaded";
        error = null;
        passes++;
        message.Visibility = Visibility.Collapsed;
        lockPanel.Visibility = Visibility.Collapsed;
        scroll.Visibility = Visibility.Visible;
        currentPage = PdfPreview.ClampPage(currentPage, pageCount);
        repeater.ItemsSource = Enumerable.Range(0, pageCount).ToList();
        textUnavailable = !result.CanSearch;
        UpdateBar();
        if (find.IsActive) StartFind(find.Query);
        if (currentPage > 1) timers.After(root.DispatcherQueue, 50, () => GoToPage(currentPage));
    }

    private void ShowLocked(string? wrong)
    {
        Release();
        state = "locked";
        lockText = wrong;
        pageCount = 0;
        scroll.Visibility = Visibility.Collapsed;
        message.Visibility = Visibility.Collapsed;
        lockPanel.Visibility = Visibility.Visible;
        lockError.Text = wrong ?? "";
        lockError.Visibility = wrong == null ? Visibility.Collapsed : Visibility.Visible;
        UpdateBar();
        passwordBox.Focus(FocusState.Programmatic);
    }

    private void Fail(string? why)
    {
        Release();
        state = "failed";
        error = why;
        pageCount = 0;
        scroll.Visibility = Visibility.Collapsed;
        lockPanel.Visibility = Visibility.Collapsed;
        message.Text = why == "online-only"
            ? "This PDF is online only. Make it available on this PC to preview it."
            : "This PDF can’t be shown. It may be damaged or unsupported.";
        message.Visibility = Visibility.Visible;
        UpdateBar();
    }

    public bool Update(FileEntry changed)
    {
        entry = changed;
        // the file was saved again: draw it afresh, keep the page, the zoom and the search; a locked file asks again (the password is not kept)
        foreach (var view in realized) { view.RenderedPixels = 0; view.LinksFor = -1; }
        Load(null);
        return true;
    }

    // MARK: pages

    private PageView NewPage()
    {
        var view = new PageView { Background = new SolidColorBrush(Microsoft.UI.Colors.White), HorizontalAlignment = HorizontalAlignment.Center, BorderBrush = new SolidColorBrush(Microsoft.UI.Colors.Gray), BorderThickness = new Thickness(1) };
        view.Children.Add(view.Picture);
        view.Children.Add(view.Overlay);
        view.Picture.IsHitTestVisible = false;
        return view;
    }

    private (double Width, double Height) SizeOf(int index) =>
        known.TryGetValue(index, out var size) ? size : opened?.FirstPage ?? (612, 792);

    private double Scale
    {
        get
        {
            if (percent is { } p) return p / 100;
            var first = opened?.FirstPage ?? (612, 792);
            var room = scroll.ActualWidth - 2 * PageMargin - 4;
            return room > 0 && first.Width > 0 ? Math.Clamp(room / first.Width, PdfPreview.MinScale, PdfPreview.MaxScale) : 1;
        }
    }

    private void Place(PageView view)
    {
        var (width, height) = SizeOf(view.Index);
        var scale = Scale;
        view.Width = Math.Max(8, width * scale);
        view.Height = Math.Max(8, height * scale);
        AutomationProperties.SetName(view, $"Page {view.Index + 1}");
        AutomationProperties.SetAutomationId(view, $"preview.pdf.page:{view.Index + 1}");
        LayoutLinks(view);
    }

    private void Attach(PageView view, int index)
    {
        view.Index = index;
        view.RenderedPixels = 0;
        view.LinksFor = -1;
        view.Picture.Source = null;
        view.Overlay.Children.Clear();
        realized.Add(view);
        Place(view);
        Render(view);
    }

    private void Detach(PageView view)
    {
        view.Work?.Cancel();
        view.Work = null;
        view.Picture.Source = null;
        view.Overlay.Children.Clear();
        view.Index = -1;
        view.RenderedPixels = 0;
        realized.Remove(view);
    }

    private void Render(PageView view)
    {
        if (opened is not { State: PdfOpenState.Loaded } document || view.Index < 0) return;
        var index = view.Index;
        var pixels = (int)Math.Clamp(Math.Round(view.Width * (root.XamlRoot?.RasterizationScale ?? 1)), 64, 4096);
        if (view.RenderedPixels >= pixels * 0.9 && view.RenderedPixels <= pixels * 1.5 && view.LinksFor == index) return;
        view.Work?.Cancel();
        var work = view.Work = new CancellationTokenSource();
        var token = work.Token;
        _ = RunAsync();

        async Task RunAsync()
        {
            try
            {
                var (picture, width, height) = await PdfLoading.RenderAsync(document, index, pixels, token);
                if (token.IsCancellationRequested || disposed || view.Index != index) { picture.Dispose(); return; }
                var bitmap = new BitmapImage();
                await bitmap.SetSourceAsync(picture);
                picture.Dispose();
                if (token.IsCancellationRequested || disposed || view.Index != index) return;
                view.Picture.Source = bitmap;
                view.RenderedPixels = pixels;
                if (!known.TryGetValue(index, out var before) || Math.Abs(before.Width - width) > 0.5 || Math.Abs(before.Height - height) > 0.5)
                {
                    known[index] = (width, height);
                    Place(view);
                }
                await LoadLinksAsync(view, index, document, token);
            }
            catch (OperationCanceledException) { }
            catch (Exception)
            {
                // one page that cannot be drawn leaves its white page empty; the rest still work
            }
        }
    }

    // MARK: links

    private readonly Dictionary<int, (PdfPageInfo Info, IReadOnlyList<PdfLink> Links)> linkCache = [];

    private async Task LoadLinksAsync(PageView view, int index, PdfOpened document, CancellationToken token)
    {
        if (document.LinkReader == null) return;
        if (!linkCache.TryGetValue(index, out var found))
        {
            var read = await Task.Run(() =>
            {
                lock (document.LinkGate)
                {
                    if (token.IsCancellationRequested) return ((PdfPageInfo, IReadOnlyList<PdfLink>)?)null;
                    var info = document.LinkReader.PageInfo(index);
                    return info == null ? null : (info, document.LinkReader.LinksOf(index));
                }
            }, CancellationToken.None);
            if (read is not { } value) return;
            if (linkCache.Count > 400) linkCache.Clear();
            linkCache[index] = found = value;
        }
        if (token.IsCancellationRequested || disposed || view.Index != index || opened != document) return;
        view.Overlay.Children.Clear();
        var n = 0;
        foreach (var link in found.Links)
        {
            n++;
            var action = link.Action;
            var button = new Button
            {
                Padding = new Thickness(0), MinWidth = 0, MinHeight = 0, HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Top, Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(0), CornerRadius = new CornerRadius(2), Tag = link,
            };
            var decision = PdfLinkPolicy.Decide(action);
            AutomationProperties.SetAutomationId(button, $"preview.pdf.link:{index + 1}:{n}");
            AutomationProperties.SetName(button, decision.Opens ? $"Link to {decision.Url!.Host}" : "Link that does nothing");
            if (decision.Opens) ToolTipService.SetToolTip(button, decision.Url!.AbsoluteUri);
            button.Click += (_, _) => OnLink(index, action);
            view.Overlay.Children.Add(button);
        }
        view.LinksFor = index;
        LayoutLinks(view);
    }

    private void LayoutLinks(PageView view)
    {
        if (view.Index < 0 || !linkCache.TryGetValue(view.Index, out var found)) return;
        var buttons = view.Overlay.Children.OfType<Button>().ToList();
        for (var i = 0; i < buttons.Count && i < found.Links.Count; i++)
        {
            var link = found.Links[i];
            var (l, t, r, b) = PdfGeometry.ToDisplay(found.Info, link.Left, link.Bottom, link.Right, link.Top);
            buttons[i].Margin = new Thickness(l * view.Width, t * view.Height, 0, 0);
            buttons[i].Width = Math.Max(4, (r - l) * view.Width);
            buttons[i].Height = Math.Max(4, (b - t) * view.Height);
        }
    }

    private void OnLink(int index, PdfLinkAction action) => PdfLinkOpener.Activate(window, action);

    // MARK: zoom, pages

    private double EffectiveScale => Scale;

    private void SetPercent(double? next)
    {
        if (state != "loaded") return;
        var page = currentPage;
        percent = next;
        Relayout(rerender: true, debounced: false);
        UpdateBar();
        timers.After(root.DispatcherQueue, 30, () => GoToPage(page));
    }

    public void ZoomIn() => SetPercent(PdfPreview.ZoomStep(EffectiveScale, 1) * 100);
    public void ZoomOut() => SetPercent(PdfPreview.ZoomStep(EffectiveScale, -1) * 100);
    public void ZoomToFit() => SetPercent(null);
    public void ActualSize() => SetPercent(100);

    private void Relayout(bool rerender, bool debounced)
    {
        foreach (var view in realized) Place(view);
        if (debounced) timers.Debounce(root.DispatcherQueue, 150, () => Relayout(rerender: true, debounced: false));
        else if (rerender)
            foreach (var view in realized.ToList()) Render(view);
        UpdateBar();
    }

    public void GoToPage(int page)
    {
        if (state != "loaded" || pageCount == 0) return;
        page = PdfPreview.ClampPage(page, pageCount);
        currentPage = page;
        UpdateBar();
        try
        {
            if (repeater.GetOrCreateElement(page - 1) is { } element)
            {
                element.UpdateLayout();
                element.StartBringIntoView(new BringIntoViewOptions { AnimationDesired = false, VerticalAlignmentRatio = 0, VerticalOffset = -PageMargin });
            }
        }
        catch (Exception) { /* the page is not there (the document changed under it) */ }
    }

    public void NextPage() => GoToPage(currentPage + 1);
    public void PreviousPage() => GoToPage(currentPage - 1);

    private void UpdateCurrentPage()
    {
        if (state != "loaded" || realized.Count == 0) return;
        var extents = new List<PdfPreview.PageExtent>();
        foreach (var view in realized)
        {
            if (view.Index < 0) continue;
            try
            {
                var top = view.TransformToVisual(scroll).TransformPoint(new Windows.Foundation.Point(0, 0)).Y;
                extents.Add(new PdfPreview.PageExtent(view.Index + 1, top, top + view.ActualHeight));
            }
            catch (Exception) { }
        }
        var page = PdfPreview.CurrentPage(currentPage, extents.OrderBy(e => e.Page), 0, scroll.ActualHeight, pageCount);
        if (page == currentPage) return;
        currentPage = page;
        UpdateBar();
    }

    private void UpdateBar()
    {
        var loaded = state == "loaded";
        pageLabel.Text = loaded ? PdfPreview.PageLabel(currentPage, pageCount) : "";
        previousPage.IsEnabled = loaded && currentPage > 1;
        nextPage.IsEnabled = loaded && currentPage < pageCount;
        zoomIn.IsEnabled = loaded && PdfPreview.CanZoomIn(EffectiveScale);
        zoomOut.IsEnabled = loaded && PdfPreview.CanZoomOut(EffectiveScale);
        fit.Visibility = percent != null ? Visibility.Visible : Visibility.Collapsed;
        fit.IsEnabled = loaded;
        AutomationProperties.SetName(pageLabel, pageLabel.Text);
    }

    private void OnWheel(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs e)
    {
        var control = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (!control) return;
        var delta = e.GetCurrentPoint(scroll).Properties.MouseWheelDelta;
        if (delta > 0) ZoomIn();
        else if (delta < 0) ZoomOut();
        e.Handled = true;
    }

    // MARK: find

    public void ShowFind()
    {
        if (state != "loaded") return;
        findBar.Visibility = Visibility.Visible;
        findField.Focus(FocusState.Programmatic);
        findField.SelectAll();
        UpdateFindUi();
    }

    private void CloseFind()
    {
        findBar.Visibility = Visibility.Collapsed;
        searching?.Cancel();
        lock (findLock) { find.Clear(); matches.Clear(); }
        findField.Text = "";
        UpdateFindUi();
        window.FocusActivePane?.Invoke();
    }

    private void OnFindKey(object sender, KeyRoutedEventArgs e)
    {
        switch (e.Key)
        {
            case VirtualKey.Enter:
                StepMatch(Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down) ? -1 : 1);
                e.Handled = true;
                break;
            case VirtualKey.Escape:
                CloseFind();
                e.Handled = true;
                break;
        }
    }

    private void StartFind(string query)
    {
        searching?.Cancel();
        var cancel = searching = new CancellationTokenSource();
        lock (findLock)
        {
            find.Start(query);
            matches.Clear();
        }
        UpdateFindUi();
        if (!find.IsActive || opened is not { } document) return;
        if (!document.CanSearch) { textUnavailable = true; UpdateFindUi(); return; }
        textUnavailable = false;
        var dispatcher = root.DispatcherQueue;
        var first = true;
        _ = Task.Run(() =>
        {
            try
            {
                PdfFind.Run(document.PageCount, page =>
                {
                    lock (document.FindGate) return document.FindReader!.TextOf(page, cancel.Token);
                }, query, match =>
                {
                    bool keep;
                    lock (findLock)
                    {
                        if (cancel.IsCancellationRequested) return false;
                        keep = find.Found();
                        if (keep) matches.Add(match);
                    }
                    if (first && keep)
                    {
                        first = false;
                        dispatcher.TryEnqueue(() => { if (!cancel.IsCancellationRequested && !disposed) StepMatch(0); });
                    }
                    QueueFindUi(dispatcher, cancel);
                    return keep;
                }, cancel.Token);
            }
            catch (OperationCanceledException) { return; }
            catch (Exception) { /* a page that cannot be read ends the search with what it has */ }
            lock (findLock) { if (!cancel.IsCancellationRequested) find.Finish(); }
            QueueFindUi(dispatcher, cancel);
        });
    }

    private void QueueFindUi(Microsoft.UI.Dispatching.DispatcherQueue dispatcher, CancellationTokenSource cancel)
    {
        lock (findLock)
        {
            if (findUpdateQueued) return;
            findUpdateQueued = true;
        }
        dispatcher.TryEnqueue(() =>
        {
            lock (findLock) findUpdateQueued = false;
            if (!cancel.IsCancellationRequested && !disposed) UpdateFindUi();
        });
    }

    /// <summary>Moves to the next / previous match (0 = just show the current one) and shows the page it is on.</summary>
    public void FindNext() => StepMatch(1);
    public void FindPrevious() => StepMatch(-1);

    private void StepMatch(int direction)
    {
        PdfMatch? match = null;
        lock (findLock)
        {
            if (direction > 0) find.Next();
            else if (direction < 0) find.Previous();
            if (find.Current is { } current && current < matches.Count) match = matches[current];
        }
        UpdateFindUi();
        if (match is { } found) GoToPage(found.Page + 1);
    }

    private void UpdateFindUi()
    {
        lock (findLock)
        {
            findCount.Text = textUnavailable && find.IsActive ? "Can’t search this PDF" : find.Label;
            var any = find.Count > 0;
            findPrevious.IsEnabled = findNext.IsEnabled = any;
        }
    }

    // MARK: state

    public object? TestState
    {
        get
        {
            object findState;
            lock (findLock)
            {
                findState = new
                {
                    query = find.Query, label = find.Label, count = find.Count, current = find.Current, searching = find.IsSearching, capped = find.IsCapped,
                    currentPage = find.Current is { } c && c < matches.Count ? matches[c].Page + 1 : (int?)null,
                    pages = matches.Select(m => m.Page + 1).Distinct().Take(50).ToList(), shown = FindBarShown, textAvailable = !textUnavailable,
                };
            }
            return new
            {
                state, error, pageCount, page = currentPage, pageLabel = pageLabel.Text, fit = percent == null,
                zoomPercent = percent, zoomScale = Math.Round(EffectiveScale, 3), zoomLabel = PdfPreview.ZoomLabel(EffectiveScale, percent == null),
                find = findState, passes, locked = state == "locked", lockError = lockText,
                message = message.Visibility == Visibility.Visible ? message.Text : null,
                openMilliseconds = opened?.OpenMilliseconds, inMemory = opened?.InMemory, canSearch = opened?.CanSearch,
                firstPage = opened == null ? null : new { width = opened.FirstPage.Width, height = opened.FirstPage.Height },
                realizedPages = realized.Where(v => v.Index >= 0).Select(v => v.Index + 1).OrderBy(i => i).Take(30).ToList(),
                renderedPages = realized.Count(v => v.Picture.Source != null),
                links = realized.Where(v => v.Index >= 0).OrderBy(v => v.Index).Take(6).Select(v => new
                {
                    page = v.Index + 1, count = v.Overlay.Children.Count, width = Math.Round(v.Width, 1), height = Math.Round(v.Height, 1),
                }).ToList(),
                openedLinks = PdfLinkOpener.Opened, blockedActions = PdfLinkOpener.BlockedCount,
                blocked = PdfLinkOpener.BlockedList.Select(b => new { kind = b.Kind, reason = b.Reason }).ToList(),
                boxWidth = Math.Round(scroll.ActualWidth, 1), boxHeight = Math.Round(scroll.ActualHeight, 1),
            };
        }
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        loading.Cancel();
        searching?.Cancel();
        timers.Stop();
        PdfLoading.RendererLet();
        foreach (var view in realized) { view.Work?.Cancel(); view.Picture.Source = null; }
        var old = opened;
        opened = null;
        if (old != null) _ = Task.Run(old.Dispose);
        passwordBox.Password = "";
    }
}

/// <summary>Small timers for a renderer: one debounce slot and one "after" slot, all stopped when the renderer goes.</summary>
internal sealed class DispatcherQueueTimerHolder
{
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? debounce, after;

    public void Debounce(Microsoft.UI.Dispatching.DispatcherQueue queue, int milliseconds, Action run)
    {
        debounce?.Stop();
        debounce = Start(queue, milliseconds, run);
    }

    public void After(Microsoft.UI.Dispatching.DispatcherQueue queue, int milliseconds, Action run)
    {
        after?.Stop();
        after = Start(queue, milliseconds, run);
    }

    private static Microsoft.UI.Dispatching.DispatcherQueueTimer Start(Microsoft.UI.Dispatching.DispatcherQueue queue, int milliseconds, Action run)
    {
        var timer = queue.CreateTimer();
        timer.Interval = TimeSpan.FromMilliseconds(milliseconds);
        timer.IsRepeating = false;
        timer.Tick += (_, _) => { timer.Stop(); run(); };
        timer.Start();
        return timer;
    }

    public void Stop()
    {
        debounce?.Stop();
        after?.Stop();
    }
}
