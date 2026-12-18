using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.IconView;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Features.PreviewMedia;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Foundation;

namespace SuperExplorer.App.Features.MediaViewer;

/// <summary>
/// The picture and video viewer of one tab (the Mac's X17): a large panel over the file area that shows one item of a list, steps with
/// the arrow keys (no wrap), jumps with Home / End, closes with Esc and keeps a filmstrip with the item on show in the middle. The
/// picture or video itself is the preview pane's renderer. The list is <see cref="MediaSequence"/>; it follows the folder.
/// </summary>
internal sealed class MediaViewerPanel
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<WindowContext, MediaViewerPanel> All = [];
    public static MediaViewerPanel? For(WindowContext window) => All.TryGetValue(window, out var found) ? found : null;

    private const double TileWidth = 74, TileSpacing = 8, StripHeight = 90;

    private readonly WindowContext window;
    private readonly Grid panel = new();
    private ViewerWindow? viewerWindow;
    private FrameworkElement? headerBar;
    private Button? fullScreenButton;
    private bool fullScreen, closing;
    private readonly TextBlock title = new();
    private readonly TextBlock subtitle = new();
    private readonly ContentHost content = new();
    private readonly ListView strip = new();
    private readonly Button previous = Edge("\uE76B", "Previous", "viewer.previous-button");
    private readonly Button next = Edge("\uE76C", "Next", "viewer.next-button");
    private readonly Dictionary<string, FileEntry> entries = new(PathUtil.Comparer);
    private readonly CancellationTokenSource lifetime = new();
    private readonly Microsoft.UI.Dispatching.DispatcherQueue queue = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();

    private bool open, disposed, fixedSet;
    private MediaSequence sequence = MediaSequence.Empty;
    private PaneId pane;
    private IPreviewRenderer? renderer;
    private string? shownPath;
    private int generation, direction = 1, steps, selectionTicket;
    private PaneEntries? following;
    private Action? followHandler;

    public MediaViewerPanel(WindowContext window)
    {
        this.window = window;
        All.Add(window, this);
        Build();
        window.WhenClosed(() => { disposed = true; lifetime.Cancel(); StopFollowing(); Release(); CloseWindow(); });
    }

    public bool IsFullScreen => fullScreen;
    internal FrameworkElement Root => panel;

    /// <summary>The user closed the window itself (its X): the viewer is over.</summary>
    internal void WindowClosedByUser()
    {
        if (closing) return;
        viewerWindow = null;
        if (open) Close();
    }
    public bool IsOpen => open;
    public MediaSequence Sequence => sequence;

    // MARK: building

    private static Button Edge(string glyph, string name, string id)
    {
        var button = new Button
        {
            Content = new FontIcon { Glyph = glyph, FontSize = 16 }, IsTabStop = false, Width = 40, Height = 64,
            CornerRadius = new CornerRadius(8), VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetAutomationId(button, id);
        AutomationProperties.SetName(button, name);
        ToolTipService.SetToolTip(button, name);
        return button;
    }

    private void Build()
    {
        panel.Background = (Brush)Application.Current.Resources["SolidBackgroundFillColorBaseBrush"];
        AutomationProperties.SetAutomationId(panel, "viewer.window");
        AutomationProperties.SetName(panel, "Viewer");
        panel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        panel.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        panel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var header = new Grid { Padding = new Thickness(16, 8, 8, 8), ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        title.FontSize = 16;
        title.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        subtitle.Opacity = 0.7;
        AutomationProperties.SetAutomationId(title, "viewer.title");
        AutomationProperties.SetAutomationId(subtitle, "viewer.subtitle");
        header.Children.Add(new StackPanel { Children = { title, subtitle } });
        fullScreenButton = new Button
        {
            Content = new FontIcon { Glyph = "\uE740", FontSize = 12 }, IsTabStop = false,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
        };
        AutomationProperties.SetAutomationId(fullScreenButton, "viewer.fullscreen");
        AutomationProperties.SetName(fullScreenButton, "Full screen");
        ToolTipService.SetToolTip(fullScreenButton, "Full screen (F11)");
        fullScreenButton.Click += (_, _) => ToggleFullScreen();
        var close = new Button
        {
            Content = new FontIcon { Glyph = "\uE711", FontSize = 12 }, IsTabStop = false,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
        };
        AutomationProperties.SetAutomationId(close, "viewer.close");
        AutomationProperties.SetName(close, "Close viewer");
        ToolTipService.SetToolTip(close, "Close (Esc)");
        close.Click += (_, _) => Close();
        header.ColumnDefinitions.Insert(1, new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(fullScreenButton, 1);
        header.Children.Add(fullScreenButton);
        Grid.SetColumn(close, 2);
        header.Children.Add(close);
        headerBar = header;
        panel.Children.Add(header);

        var stage = new Grid();
        stage.Children.Add(content);
        previous.HorizontalAlignment = HorizontalAlignment.Left;
        previous.Margin = new Thickness(8, 0, 0, 0);
        next.HorizontalAlignment = HorizontalAlignment.Right;
        next.Margin = new Thickness(0, 0, 8, 0);
        previous.Click += (_, _) => Step(-1);
        next.Click += (_, _) => Step(1);
        stage.Children.Add(previous);
        stage.Children.Add(next);
        AutomationProperties.SetAutomationId(content, "viewer.content");
        Grid.SetRow(stage, 1);
        panel.Children.Add(stage);

        strip.SelectionMode = ListViewSelectionMode.Single;
        strip.IsTabStop = false;
        strip.Height = StripHeight;
        strip.Padding = new Thickness(8, 4, 8, 4);
        strip.ItemsPanel = (ItemsPanelTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(
            "<ItemsPanelTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'><ItemsStackPanel Orientation='Horizontal'/></ItemsPanelTemplate>");
        ScrollViewer.SetHorizontalScrollBarVisibility(strip, ScrollBarVisibility.Hidden);
        ScrollViewer.SetHorizontalScrollMode(strip, ScrollMode.Enabled);
        ScrollViewer.SetVerticalScrollBarVisibility(strip, ScrollBarVisibility.Disabled);
        strip.ItemTemplate = (DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load(
            "<DataTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'><Grid/></DataTemplate>");
        strip.ContainerContentChanging += OnTile;
        strip.SelectionChanged += (_, _) =>
        {
            if (strip.SelectedIndex is >= 0 and var i && i != sequence.Index) GoTo(sequence.GoTo(i));
        };
        AutomationProperties.SetAutomationId(strip, "viewer.filmstrip");
        Grid.SetRow(strip, 2);
        panel.Children.Add(strip);
        panel.IsTabStop = true;
        panel.PreviewKeyDown += OnKey;
    }

    internal void TakeKeyboard() => panel.Focus(FocusState.Programmatic);

    /// <summary>The viewer's own keys (its window is not the file window, so the app's key router never sees them).</summary>
    private void OnKey(object sender, Microsoft.UI.Xaml.Input.KeyRoutedEventArgs e)
    {
        var ctrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control)
            .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (ctrl) return;
        switch (e.Key)
        {
            case Windows.System.VirtualKey.Left: Step(-1); break;
            case Windows.System.VirtualKey.Right: Step(1); break;
            case Windows.System.VirtualKey.Home: JumpFirst(); break;
            case Windows.System.VirtualKey.End: JumpLast(); break;
            case Windows.System.VirtualKey.Space: if (VideoOnShow) TogglePlay(); else return; break;
            case Windows.System.VirtualKey.F11: ToggleFullScreen(); break;
            case Windows.System.VirtualKey.Escape: if (fullScreen) SetFullScreen(false); else Close(); break;
            default: return;
        }
        e.Handled = true;
    }

    public void ToggleFullScreen() => SetFullScreen(!fullScreen);

    /// <summary>Full screen is black with the header and the filmstrip put away (the Mac's viewer does the same).</summary>
    public void SetFullScreen(bool on)
    {
        if (!open || viewerWindow == null || on == fullScreen) return;
        fullScreen = on;
        viewerWindow.AppWindow.SetPresenter(on ? Microsoft.UI.Windowing.AppWindowPresenterKind.FullScreen : Microsoft.UI.Windowing.AppWindowPresenterKind.Default);
        panel.Background = on ? new SolidColorBrush(Microsoft.UI.Colors.Black) : (Brush)Application.Current.Resources["SolidBackgroundFillColorBaseBrush"];
        panel.RequestedTheme = on ? ElementTheme.Dark : ElementTheme.Default;
        if (headerBar != null) headerBar.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
        strip.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
        if (fullScreenButton != null) ((FontIcon)fullScreenButton.Content).Glyph = on ? "\uE73F" : "\uE740";
        panel.Focus(FocusState.Programmatic);
    }

    private void CloseWindow()
    {
        var w = viewerWindow;
        viewerWindow = null;
        if (w == null) return;
        closing = true;
        try { w.Close(); } catch (Exception) { }
        closing = false;
    }

    // MARK: opening, closing

    /// <summary>Shows <paramref name="opened"/>: one item = the folder's pictures and videos, several = those, a fixed set = as given.</summary>
    public void Open(PaneId from, IReadOnlyList<FileEntry> shown, IReadOnlyList<FileEntry> opened, bool fixedList = false)
    {
        if (disposed || window.IsClosed) return;
        var made = MediaSequence.For(shown, opened, fixedList);
        if (made.IsEmpty) return;
        pane = from;
        fixedSet = fixedList || opened.Count(ViewerKinds.IsViewable) > 1;
        sequence = made;
        entries.Clear();
        foreach (var entry in shown.Concat(opened)) entries[entry.Path] = entry;
        shownPath = null;
        if (!open)
        {
            open = true;
            fullScreen = false;
            viewerWindow = new ViewerWindow(this, window);
            viewerWindow.Show();
            Follow();
        }
        else viewerWindow?.Activate();
        strip.ItemsSource = sequence.Paths.ToList();
        Show();
    }

    public void Close()
    {
        if (!open) return;
        open = false;
        generation++;
        StopFollowing();
        Release();
        shownPath = null;
        fullScreen = false;
        strip.ItemsSource = null;
        CloseWindow();
        window.FocusActivePane?.Invoke();
    }

    public void Step(int by) { if (open) GoTo(sequence.Step(by)); }
    public void JumpFirst() { if (open) GoTo(sequence.First()); }
    public void JumpLast() { if (open) GoTo(sequence.Last()); }

    /// <summary>Space plays or pauses a video on show.</summary>
    public void TogglePlay() => (renderer as MediaRenderer)?.TogglePlay();
    public bool VideoOnShow => renderer is MediaRenderer;

    private void GoTo(MediaSequence to)
    {
        if (to.Index == sequence.Index && shownPath != null) return;
        direction = to.Index >= sequence.Index ? 1 : -1;
        sequence = to;
        steps++;
        Show();
    }

    // MARK: what is shown

    private void Show()
    {
        if (sequence.Current is not { } path) { Close(); return; }
        title.Text = Path.GetFileName(path);
        if (viewerWindow != null) viewerWindow.Title = Path.GetFileName(path) + " — " + sequence.Position;
        subtitle.Text = sequence.Position;
        previous.IsEnabled = sequence.CanStepBack;
        next.IsEnabled = sequence.CanStepForward;
        if (strip.SelectedIndex != sequence.Index) strip.SelectedIndex = sequence.Index;
        CenterStrip();
        ScheduleSelection(path);

        if (shownPath != null && PathUtil.Same(shownPath, path)) return;
        shownPath = path;
        var entry = entries.TryGetValue(path, out var known) ? known : Stand(path);
        generation++;
        Release();
        var contributions = window.Registry.PreviewRenderers.Items;
        var best = -1; var top = 0;
        for (var i = 0; i < contributions.Count; i++)
        {
            int score;
            try { score = contributions[i].Match(entry); } catch (Exception) { score = 0; }
            if (score > top) { top = score; best = i; }
        }
        try
        {
            renderer = best >= 0 ? contributions[best].Make(new PreviewRendererContext(window, entry)) : new CardRenderer(window, [entry]);
        }
        catch (Exception error)
        {
            window.Services.Log.Write($"viewer renderer failed for {path}: {error.Message}");
            renderer = new CardRenderer(window, [entry]);
        }
        content.Children.Add(renderer.Element);
        if (renderer is MediaRenderer video) _ = PlayWhenReadyAsync(video, generation);
    }

    /// <summary>A video starts when shown, once it is ready; stepping away releases it.</summary>
    private async Task PlayWhenReadyAsync(MediaRenderer video, int asked)
    {
        for (var wait = 0; wait < 100 && !video.CanPlay; wait++)
        {
            await Task.Delay(50);
            if (asked != generation || disposed) return;
        }
        if (asked == generation && open && video.CanPlay && !video.IsPlaying) video.TogglePlay();
    }

    /// <summary>The file view's selection follows the item on show, 120 ms after the last step.</summary>
    private void ScheduleSelection(string path)
    {
        var ticket = ++selectionTicket;
        _ = Task.Delay(120).ContinueWith(_ => queue.TryEnqueue(() =>
        {
            if (ticket != selectionTicket || !open || disposed || window.IsClosed) return;
            window.Model.SetSelection(pane, [path]);
        }), TaskScheduler.Default);
    }

    private void Release()
    {
        var old = renderer;
        renderer = null;
        content.Children.Clear();
        try { old?.Dispose(); }
        catch (Exception error) { window.Services.Log.Write($"viewer renderer dispose failed: {error.Message}"); }
    }

    private static FileEntry Stand(string path) => new() { Path = path, Name = Path.GetFileName(path), Size = 1 };

    // MARK: the filmstrip

    private void OnTile(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.InRecycleQueue || args.Item is not string path) return;
        if (args.ItemContainer.ContentTemplateRoot is not Grid root) return;
        root.Children.Clear();
        var image = new Image { Width = TileWidth - 8, Height = 64, Stretch = Stretch.UniformToFill };
        root.Width = TileWidth - 8;
        root.Height = 64;
        root.CornerRadius = new CornerRadius(4);
        root.Background = (Brush)Application.Current.Resources["ControlFillColorSecondaryBrush"];
        root.Children.Add(image);
        AutomationProperties.SetAutomationId(args.ItemContainer, "viewer.tile:" + path);
        AutomationProperties.SetName(args.ItemContainer, Path.GetFileName(path));
        args.ItemContainer.MinWidth = TileWidth - 8;
        args.ItemContainer.Padding = new Thickness(0);
        args.ItemContainer.Margin = new Thickness(0, 0, TileSpacing / 2, 0);
        _ = LoadTileAsync(path, image);
    }

    private async Task LoadTileAsync(string path, Image image)
    {
        try
        {
            var entry = entries.TryGetValue(path, out var known) ? known : Stand(path);
            var scale = panel.XamlRoot?.RasterizationScale ?? 1;
            var pixels = (int)Math.Round(64 * scale);
            var service = IconViewState.Thumbnails(window);
            var made = await service.ThumbnailAsync(entry, pixels, lifetime.Token);
            if (made != null) { image.Source = IconViewState.Bitmap(made); return; }
            image.Stretch = Stretch.Uniform;
            image.Source = await IconViewState.IconAsync(window, entry, pixels, lifetime.Token);
        }
        catch (OperationCanceledException) { }
        catch (Exception error) { window.Services.Log.Write($"no filmstrip picture for {path}: {error.Message}"); }
    }

    /// <summary>The item on show goes to the middle of the strip, not animated.</summary>
    private void CenterStrip()
    {
        queue.TryEnqueue(() =>
        {
            if (!open || strip.ItemsSource == null) return;
            strip.ScrollIntoView(sequence.Current, ScrollIntoViewAlignment.Leading);
            if (FindScroller(strip) is { } scroller)
                scroller.ChangeView(MediaSequence.CenterOffset(sequence.Index, TileWidth - 8 + TileSpacing / 2, 0, strip.ActualWidth), null, null, disableAnimation: true);
        });
    }

    private static ScrollViewer? FindScroller(DependencyObject root)
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var child = VisualTreeHelper.GetChild(root, i);
            if (child is ScrollViewer found) return found;
            if (FindScroller(child) is { } deeper) return deeper;
        }
        return null;
    }

    // MARK: following the folder

    private void Follow()
    {
        StopFollowing();
        following = window.Model.Entries(pane);
        followHandler = () =>
        {
            if (!open || disposed || following == null) return;
            var viewable = following.Entries.Where(ViewerKinds.IsViewable).ToList();
            foreach (var entry in viewable) entries[entry.Path] = entry;
            var was = sequence.Current;
            var after = sequence.Follow(viewable.Select(e => e.Path).ToList(), fixedSet);
            if (after.IsEmpty) { Close(); return; }
            if (after.Paths.SequenceEqual(sequence.Paths, PathUtil.Comparer) && PathUtil.Same(after.Current, was)) return;
            sequence = after;
            strip.ItemsSource = sequence.Paths.ToList();
            Show();
        };
        following.Changed += followHandler;
    }

    private void StopFollowing()
    {
        if (following != null && followHandler != null) following.Changed -= followHandler;
        following = null;
        followHandler = null;
    }

    // MARK: for tests

    public object Describe() => new
    {
        open,
        path = open ? sequence.Current : null,
        index = open ? sequence.Index : -1,
        count = open ? sequence.Count : 0,
        position = open ? sequence.Position : null,
        title = open ? title.Text : null,
        canStepBack = open && sequence.CanStepBack,
        canStepForward = open && sequence.CanStepForward,
        fullScreen,
        windowHandle = (long)(viewerWindow?.Handle ?? 0),
        video = open && renderer is MediaRenderer,
        playing = open && renderer is MediaRenderer { IsPlaying: true },
        paths = open ? sequence.Paths.Take(200).ToList() : null,
        fixedSet,
        steps,
        rendererState = open ? renderer?.TestState : null,
    };
}

/// <summary>The viewer's own window: a normal window the user can move, resize and make full screen.</summary>
internal sealed class ViewerWindow : Window
{
    public nint Handle { get; }

    public ViewerWindow(MediaViewerPanel viewer, WindowContext owner)
    {
        Handle = WinRT.Interop.WindowNative.GetWindowHandle(this);
        Content = viewer.Root;
        Title = "Viewer";
        AppWindow.SetIcon(System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", "SuperExplorer.ico"));
        var width = 1100; var height = 760;
        if (owner.Host?.AppWindow is { } main)
        {
            AppWindow.Resize(new Windows.Graphics.SizeInt32(width, height));
            AppWindow.Move(new Windows.Graphics.PointInt32(main.Position.X + Math.Max(0, (main.Size.Width - width) / 2), main.Position.Y + Math.Max(0, (main.Size.Height - height) / 2)));
        }
        Activated += (_, args) => { if (args.WindowActivationState != WindowActivationState.Deactivated) viewer.TakeKeyboard(); };
        AppWindow.Closing += (_, _) => viewer.WindowClosedByUser();
    }

    public void Show() => Activate();
}
