using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Chrome;
using SuperExplorer.App.Features.Terminal;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Tabs;

/// <summary>One tab: its own browsing state (folder, history, selection, view, sort) and the shell that shows it.</summary>
public sealed record BrowserTab(TabViewItem Item, WindowContext Context, ShellView Shell);

/// <summary>A window: tabs in the title bar, the chosen tab's shell below them.</summary>
public sealed partial class TabWindow : Window
{
    private readonly WindowManager manager;
    private BrowserTab? showing;

    /// <summary>The frame while not maximised or minimised: what the session keeps.</summary>
    public WindowFrame Frame { get; private set; } = new(0, 0, 1100, 700);
    public bool IsMaximized { get; private set; }
    public nint Handle { get; }
    public WindowManager Manager => manager;

    internal TabWindow(WindowManager manager)
    {
        this.manager = manager;
        InitializeComponent();
        Title = AppInfo.Name;
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "SuperExplorer.ico")); // taskbar, Alt+Tab
        Handle = WinRT.Interop.WindowNative.GetWindowHandle(this);
        Root.RequestedTheme = manager.Services.Environment.Appearance switch
        {
            Appearance.Light => ElementTheme.Light,
            Appearance.Dark => ElementTheme.Dark,
            _ => ElementTheme.Default,
        };
        ApplyBackdrop();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(DragArea);
        Root.ActualThemeChanged += (_, _) => ApplyTitleBarTheme();
        Root.Loaded += (_, _) =>
        {
            ApplyTitleBarTheme();
            // room for the caption buttons, and a piece of title bar to take hold of
            var scale = Root.XamlRoot.RasterizationScale;
            DragArea.MinWidth = AppWindow.TitleBar.RightInset / scale + 48;
        };

        Strip.AddTabButtonClick += (_, _) =>
        {
            if (Chosen is { } tab) _ = manager.NewTabAsync(tab.Context);
        };
        Strip.TabCloseRequested += (_, args) =>
        {
            if (args.Tab.Tag is BrowserTab tab) CloseTab(tab.Context);
        };
        Strip.SelectionChanged += (_, _) => ShowSelected();
        // a drag along the strip reorders
        Strip.TabItemsChanged += (_, _) =>
        {
            Number();
            manager.Changed();
        };
        Strip.TabDroppedOutside += (_, args) =>
        {
            if (args.Tab.Tag is BrowserTab tab) DispatcherQueue.TryEnqueue(() => manager.TearOut(this, tab));
        };
        // the keys work with the keyboard on the tabs too
        KeyRouter.Attach(Strip, Shells, () => Chosen!.Context);

        AppWindow.Changed += (_, args) =>
        {
            if (!args.DidPositionChange && !args.DidSizeChange && !args.DidPresenterChange) return;
            if (NoteFrame()) manager.Changed();
        };
        Activated += (_, args) =>
        {
            if (args.WindowActivationState != WindowActivationState.Deactivated) manager.CameForward(this);
        };
        Closed += (_, _) => manager.Closed(this);
        // the X button and Alt+F4: a busy terminal is asked about first
        AppWindow.Closing += (sender, args) =>
        {
            if (closeAllowed || !BusyTerminals().Any() || TerminalCloseGuard.Confirm()) return;
            args.Cancel = true;
            DispatcherQueue.TryEnqueue(() => _ = RequestCloseAsync());
        };
    }

    public IReadOnlyList<BrowserTab> Tabs => Strip.TabItems.OfType<TabViewItem>().Select(i => (BrowserTab)i.Tag).ToList();
    public BrowserTab? Chosen => (Strip.SelectedItem as TabViewItem)?.Tag as BrowserTab ?? showing ?? Tabs.FirstOrDefault();
    /// <summary>The chosen tab's context.</summary>
    public WindowContext Context => Chosen!.Context;
    public int SelectedIndex => Chosen is { } tab ? Strip.TabItems.IndexOf(tab.Item) : 0;

    // MARK: tabs

    /// <summary>Adds a tab for <paramref name="state"/> at <paramref name="index"/> (the end when null).</summary>
    internal BrowserTab Add(BrowserState state, bool activate, int? index = null)
    {
        var services = manager.Services;
        var model = new BrowserModel(state, services.Directories, LogicalNameComparer.Instance);
        var context = new WindowContext(model, manager.Registry, services) { Host = this };
        var shell = new ShellView(context) { Visibility = Visibility.Collapsed };
        // the strip names a dragged tab by its content (with none it takes the first tab): the shells are below, so an empty one
        var item = new TabViewItem { Content = new Grid() };
        var tab = new BrowserTab(item, context, shell);
        item.Tag = tab;
        TakeFiles(tab);

        model.PaneChanged += _ =>
        {
            Name(tab);
            manager.Changed();
        };
        model.ActivePaneChanged += _ =>
        {
            Name(tab);
            manager.Changed();
        };
        model.LayoutChanged += () =>
        {
            manager.Changed();
            if (ReferenceEquals(showing, tab)) UpdateMinimum(tab);
        };
        model.SelectionChanged += _ => manager.Changed();

        Name(tab);
        Shells.Children.Add(shell);
        Strip.TabItems.Insert(Math.Clamp(index ?? Strip.TabItems.Count, 0, Strip.TabItems.Count), item);
        if (activate || Strip.TabItems.Count == 1) Strip.SelectedItem = item;
        ShowSelected();
        manager.Created(context);
        manager.Changed();
        return tab;
    }

    /// <summary>
    /// A new tab right after the one <paramref name="from"/> is in, on <paramref name="path"/>, shown the way that one's pane is
    /// (view, sort, hidden files).
    /// </summary>
    public void OpenTab(string path, WindowContext from, bool activate = true)
    {
        var index = Tabs.ToList().FindIndex(t => ReferenceEquals(t.Context, from));
        Add(WindowManager.StateFor(path, from), activate, index < 0 ? null : index + 1);
    }

    /// <summary>Shows <paramref name="tab"/> and brings this window forward (the palette's "go to tab").</summary>
    internal void ShowTab(BrowserTab tab)
    {
        Strip.SelectedItem = tab.Item;
        if (manager.Services.Environment.IsE2E) AppWindow.Show(activateWindow: false);
        else Activate();
    }

    private bool closeAllowed;

    internal IReadOnlyList<BusyTerminal> BusyTerminals() =>
        Tabs.SelectMany(t => TerminalCloseGuard.Busy(t.Context, TerminalCloseGuard.PanesOf(t.Context))).ToList();

    /// <summary>Closes the window (Ctrl+Shift+W, the last tab), after asking about busy terminals.</summary>
    public async Task RequestCloseAsync()
    {
        if (!await TerminalCloseGuard.AllowAsync(Context, BusyTerminals())) return;
        closeAllowed = true;
        Close();
    }

    /// <summary>Closes the tab; the last one takes the window with it (and stays in the session if that was the last window).</summary>
    public void CloseTab(WindowContext context)
    {
        var busy = TerminalCloseGuard.Busy(context, TerminalCloseGuard.PanesOf(context));
        if (Tabs.Count > 1 && busy.Count > 0)
        {
            _ = CloseBusyTabAsync(context, busy);
            return;
        }
        DropTab(context);
    }

    private async Task CloseBusyTabAsync(WindowContext context, IReadOnlyList<BusyTerminal> busy)
    {
        // the tab is shown, so the question is about what the user sees
        if (Tabs.FirstOrDefault(t => ReferenceEquals(t.Context, context)) is { } tab) Strip.SelectedItem = tab.Item;
        if (await TerminalCloseGuard.AllowAsync(context, busy)) DropTab(context);
    }

    /// <summary>Takes the tab away without asking (a tab dragged out goes on in its new window).</summary>
    internal void DropTab(WindowContext context)
    {
        var tabs = Tabs.ToList();
        var index = tabs.FindIndex(t => ReferenceEquals(t.Context, context));
        if (index < 0) return;
        if (tabs.Count == 1)
        {
            // later: this may be running inside a click in the very window that goes
            DispatcherQueue.TryEnqueue(() => _ = RequestCloseAsync());
            return;
        }
        if (ReferenceEquals(Strip.SelectedItem, tabs[index].Item)) Strip.SelectedItem = tabs[index + 1 < tabs.Count ? index + 1 : index - 1].Item;
        Remove(tabs[index]);
    }

    internal void Remove(BrowserTab tab)
    {
        Strip.TabItems.Remove(tab.Item);
        ShowSelected();
        Shells.Children.Remove(tab.Shell);
        tab.Context.Close();
        tab.Context.Model.Dispose(); // its folder is no longer watched
        manager.Changed();
    }

    internal void DisposeAll()
    {
        foreach (var tab in Tabs)
        {
            tab.Context.Close();
            tab.Context.Model.Dispose();
        }
        Shells.Children.Clear(); // the views let go of what they listen to
    }

    /// <summary>Ctrl+Tab and Ctrl+Shift+Tab: round the tabs.</summary>
    public void Step(int offset)
    {
        var count = Strip.TabItems.Count;
        if (count > 1) Strip.SelectedIndex = ((SelectedIndex + offset) % count + count) % count;
    }

    private void ShowSelected()
    {
        if ((Strip.SelectedItem as TabViewItem)?.Tag is not BrowserTab tab) return; // between two halves of a reorder
        foreach (var child in Shells.Children) child.Visibility = ReferenceEquals(child, tab.Shell) ? Visibility.Visible : Visibility.Collapsed;
        Title = TitleOf(tab);
        if (ReferenceEquals(showing, tab)) return;
        showing = tab;
        DispatcherQueue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            if (ReferenceEquals(showing, tab)) UpdateMinimum(tab);
            if (ReferenceEquals(showing, tab)) tab.Context.FocusActivePane?.Invoke();
        });
        manager.Changed();
    }

    /// <summary>
    /// The window can not be made smaller than the chosen tab's panes need (<see cref="SplitMetrics"/>): its chrome plus every column
    /// and row at its minimum. A window that is smaller already (the layout just grew) grows. One pane sets no minimum of its own.
    /// </summary>
    private void UpdateMinimum(BrowserTab tab)
    {
        // a window that is closing (or closed: the quit closes every window and a pane's layout changes under it) has no AppWindow any more;
        // the exception would end the app in XAML's fail-fast
        if (AppWindow?.Presenter is not OverlappedPresenter presenter) return;
        var model = tab.Context.Model;
        if (model.ActiveTab.Panes.Count <= 1)
        {
            presenter.PreferredMinimumWidth = null;
            presenter.PreferredMinimumHeight = null;
            MinimumSize = (0, 0);
            return;
        }
        var area = tab.Shell.PaneArea;
        if (area.XamlRoot == null || area.ActualWidth <= 0) return; // not laid out yet: asked again when it is shown
        var scale = area.XamlRoot.RasterizationScale;
        var need = SplitMetrics.MinimumSize(model.ActiveTab.Shape, Chrome.SplitPanel.Divider);
        var chromeWidth = AppWindow.Size.Width - area.ActualWidth * scale;
        var chromeHeight = AppWindow.Size.Height - area.ActualHeight * scale;
        var width = (int)Math.Ceiling(chromeWidth + need.Width * scale);
        var height = (int)Math.Ceiling(chromeHeight + need.Height * scale);
        presenter.PreferredMinimumWidth = width;
        presenter.PreferredMinimumHeight = height;
        MinimumSize = (width, height);
        if (presenter.State == OverlappedPresenterState.Restored && (AppWindow.Size.Width < width || AppWindow.Size.Height < height))
            AppWindow.Resize(new Windows.Graphics.SizeInt32(Math.Max(AppWindow.Size.Width, width), Math.Max(AppWindow.Size.Height, height)));
    }

    /// <summary>The smallest the window may be, in pixels (0 = no minimum of its own); for the test state.</summary>
    internal (int Width, int Height) MinimumSize { get; private set; }

    private static string TitleOf(BrowserTab tab) => $"{tab.Context.Model.ActivePane.Title} - {AppInfo.Name}";

    private void Name(BrowserTab tab)
    {
        var pane = tab.Context.Model.ActivePane;
        var path = pane.Path;
        var title = pane.Title;
        if (ReferenceEquals(showing, tab)) Title = TitleOf(tab);
        var tip = pane.IsSuperDrop ? title : path;
        if (tab.Item.Header as string == title && ToolTipService.GetToolTip(tab.Item) as string == tip) return;
        tab.Item.Header = title;
        ToolTipService.SetToolTip(tab.Item, tip);
        if (pane.IsSuperDrop) tab.Item.IconSource = new SymbolIconSource { Symbol = Symbol.Share }; // the map has no folder to take an icon from
        else _ = IconAsync(tab, path);
    }

    private async Task IconAsync(BrowserTab tab, string path)
    {
        var icons = manager.Services.Icons;
        var image = PathUtil.IsRoot(path) ? await icons.LoadOwnAsync(path) : await icons.LoadAsync(path, isDirectory: true);
        if (image != null && tab.Context.Model.ActivePane.Path == path)
            tab.Item.IconSource = new ImageIconSource { ImageSource = image };
    }

    private void Number()
    {
        for (var i = 0; i < Strip.TabItems.Count; i++)
            if (Strip.TabItems[i] is TabViewItem item) AutomationProperties.SetAutomationId(item, "tab:" + i);
    }

    // MARK: the window

    internal void Place(WindowFrame frame)
    {
        var rect = new Windows.Graphics.RectInt32((int)frame.X, (int)frame.Y, (int)frame.Width, (int)frame.Height);
        AppWindow.MoveAndResize(rect);
        // a move to a display of another scale resizes the window on the way: once more, now that it is there
        if (AppWindow.Size.Width != rect.Width || AppWindow.Size.Height != rect.Height) AppWindow.MoveAndResize(rect);
        Frame = frame;
    }

    internal void Maximize() => (AppWindow.Presenter as OverlappedPresenter)?.Maximize();

    internal void Restore() => (AppWindow.Presenter as OverlappedPresenter)?.Restore();

    /// <summary>True when what the session keeps changed.</summary>
    internal bool NoteFrame()
    {
        if (AppWindow.Presenter is not OverlappedPresenter presenter || presenter.State == OverlappedPresenterState.Minimized) return false;
        var maximized = presenter.State == OverlappedPresenterState.Maximized;
        var frame = maximized
            ? Frame
            : new WindowFrame(AppWindow.Position.X, AppWindow.Position.Y, AppWindow.Size.Width, AppWindow.Size.Height);
        if (maximized == IsMaximized && frame == Frame) return false;
        (IsMaximized, Frame) = (maximized, frame);
        return true;
    }

    internal SessionWindow Snapshot() => new(
        Frame, IsMaximized, SelectedIndex, Tabs.Select(t => t.Context.Model.State.SessionSnapshot()).ToList());

    /// <summary>Mica where the OS has it (Windows 11); the plain system background everywhere else.</summary>
    private void ApplyBackdrop()
    {
        if (!WindowChrome.IsWindows11OrNewer || !MicaController.IsSupported()) return;
        SystemBackdrop = new MicaBackdrop();
        Root.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    /// <summary>The window's frame and caption buttons follow the content's light / dark appearance.</summary>
    private void ApplyTitleBarTheme()
    {
        var dark = Root.ActualTheme == ElementTheme.Dark;
        WindowChrome.SetDarkTitleBar(Handle, dark);
        if (!AppWindowTitleBar.IsCustomizationSupported()) return;
        var bar = AppWindow.TitleBar;
        bar.ButtonBackgroundColor = bar.ButtonInactiveBackgroundColor = Microsoft.UI.Colors.Transparent;
        bar.ButtonForegroundColor = bar.ButtonHoverForegroundColor = bar.ButtonPressedForegroundColor =
            dark ? Microsoft.UI.Colors.White : Microsoft.UI.Colors.Black;
        bar.ButtonHoverBackgroundColor = Windows.UI.Color.FromArgb(0x20, 0x80, 0x80, 0x80);
        bar.ButtonPressedBackgroundColor = Windows.UI.Color.FromArgb(0x40, 0x80, 0x80, 0x80);
    }
}
