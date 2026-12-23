using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Shapes;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using Windows.System;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// The map (w_44, §5): this PC in the middle, the other computers on rings around it. The pane's view for <c>superdrop</c>. A page switch (Map | List)
/// on top, cards (questions) under it, the map or the list, and one notice at a time under them. Places come from the service (slots, or where the
/// person put a computer); the view only draws them and tells the service when one is dragged or moved.
/// </summary>
public sealed class SuperDropMapView : IPaneView
{
    private readonly PaneContext pane;
    private readonly WindowContext window;
    private readonly SuperDropService service;
    private readonly Grid root = new() { Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent) };
    private readonly SelectorBar switcher = new() { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 8, 0, 0) };
    private readonly StackPanel footer = new() { Spacing = 4, Margin = new Thickness(12, 0, 12, 6) };
    private readonly StackPanel cards = new() { Spacing = 6, Margin = new Thickness(12, 8, 12, 0) };
    private readonly ScrollViewer scroll = new()
    {
        HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        HorizontalScrollMode = ScrollMode.Auto, VerticalScrollMode = ScrollMode.Auto,
    };
    private readonly Canvas canvas = new();
    private readonly Border noticeHost = new() { Margin = new Thickness(12, 4, 12, 10) };
    private readonly SuperDropListView list;
    private readonly Dictionary<SuperDropId, SuperDropNodeView> nodes = [];
    private readonly List<UIElement> decor = [];
    private SuperDropMeView? me;
    private bool scheduled, disposed, loaded;
    private double shrink = 1;
    private (double Cx, double Cy) centre;
    private ISuperDropPage? history;

    public SuperDropMapView(PaneContext pane)
    {
        this.pane = pane;
        window = pane.Window;
        service = SuperDropService.For(window.Services);
        list = new SuperDropListView(window, service);

        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var mapItem = new SelectorBarItem { Text = "Map", Tag = SuperDropPage.Map };
        var listItem = new SelectorBarItem { Text = "List", Tag = SuperDropPage.List };
        AutomationProperties.SetAutomationId(mapItem, "superdrop.page.map");
        AutomationProperties.SetAutomationId(listItem, "superdrop.page.list");
        switcher.Items.Add(mapItem);
        switcher.Items.Add(listItem);
        history = SuperDropSeams.HistoryPage?.Invoke(window);
        if (history is not null)
        {
            var historyItem = new SelectorBarItem { Text = "History", Tag = SuperDropPage.History };
            AutomationProperties.SetAutomationId(historyItem, "superdrop.page.history");
            switcher.Items.Add(historyItem);
        }
        AutomationProperties.SetAutomationId(switcher, "superdrop.view-switch");
        AutomationProperties.SetName(switcher, "Show computers as");
        switcher.SelectedItem = switcher.Items.FirstOrDefault(i => (SuperDropPage)i.Tag == service.Settings.Page) ?? mapItem;
        switcher.SelectionChanged += (_, _) =>
        {
            if (switcher.SelectedItem?.Tag is SuperDropPage page) service.SetPage(page);
        };
        root.Children.Add(switcher);
        Grid.SetRow(cards, 1);
        root.Children.Add(cards);

        canvas.Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent);
        scroll.Content = canvas;
        AutomationProperties.SetAutomationId(scroll, "superdrop.map");
        AutomationProperties.SetName(scroll, "Super Drop map");
        Grid.SetRow(scroll, 2);
        root.Children.Add(scroll);
        Grid.SetRow(list.Element, 2);
        root.Children.Add(list.Element);
        if (history is not null)
        {
            Grid.SetRow(history.Element, 2);
            root.Children.Add(history.Element);
        }
        Grid.SetRow(noticeHost, 3);
        root.Children.Add(noticeHost);
        Grid.SetRow(footer, 4);
        root.Children.Add(footer);

        canvas.RightTapped += (_, args) =>
        {
            if (args.OriginalSource is FrameworkElement { Tag: SuperDropId }) return;
            args.Handled = true;
            var menu = new MenuFlyout();
            menu.Items.Add(SuperDropMenus.Line("superdrop.reset-arrangement", "Reset arrangement…", () => _ = SuperDropActions.ResetAsync(window)));
            menu.ShowAt(canvas, args.GetPosition(canvas));
        };
        // the panes answer a right-click nobody took with Windows' menu for the pane's folder: the map shows no folder, so it never gets that far
        root.ContextRequested += (_, args) => args.Handled = true;
        scroll.SizeChanged += (_, _) => Schedule();
        root.ActualThemeChanged += (_, _) => { Schedule(); };
        root.Loaded += (_, _) => { loaded = true; SuperDropSeams.NoteMap(window, true); Schedule(); };
        root.Unloaded += (_, _) => SuperDropSeams.NoteMap(window, false);

        Views.AddOrUpdate(window, this);
        service.Opened();
        service.Changed += Schedule;
        SuperDropSeams.Refreshed += Schedule;
        window.WhenClosed(Dispose);
        Schedule();
    }

    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<WindowContext, SuperDropMapView> Views = [];

    /// <summary>The map shown in this tab, if any (the test state and the commands ask).</summary>
    public static SuperDropMapView? For(WindowContext window) => Views.TryGetValue(window, out var view) ? view : null;

    /// <summary>What the map shows now: the page, the notice on top and the ones waiting, the size of the drawing.</summary>
    public object Describe() => new
    {
        theme = root.ActualTheme.ToString(), primaryText = (SuperDropLook.Brush(root, "TextFillColorPrimaryBrush") as Microsoft.UI.Xaml.Media.SolidColorBrush)?.Color.ToString(),
        page = service.Settings.Page.ToString().ToLowerInvariant(), notice = NoticeShown, noticesWaiting = NoticesWaiting,
        nodes = nodes.Count, canvas = new { width = Fin(canvas.Width), height = Fin(canvas.Height) }, cards = cards.Children.Count,
        list = new { column = list.SortColumn.ToString().ToLowerInvariant(), ascending = list.Ascending, rows = list.Rows().Select(r => r.Name).ToList() },
        empty = canvas.Children.OfType<FrameworkElement>().Any(c => AutomationProperties.GetAutomationId(c) == "superdrop.empty"),
    };

    /// <summary>Where a computer's block is on the canvas (points) and where its disc is, from this PC's disc.</summary>
    public object? Describe(SuperDropId id) => nodes.TryGetValue(id, out var node)
        ? new { left = Fin(node.Left), top = Fin(node.Top), x = Fin(node.Left + SuperDropArrangement.NodeWidth / 2 - centre.Cx), y = Fin(node.Top + 38 - centre.Cy), focused = node.Button.FocusState != FocusState.Unfocused }
        : null;

    /// <summary>JSON has no NaN or infinity (a view not yet laid out has both).</summary>
    internal static double Fin(double value) => double.IsFinite(value) ? Math.Round(value, 1) : 0;

    public FrameworkElement Element => root;

    /// <summary>The keyboard goes to the chosen computer, else the first one.</summary>
    public void FocusContent()
    {
        if (service.Settings.Page == SuperDropPage.List) { list.Focus(); return; }
        if (service.Selected is { } id && nodes.TryGetValue(id, out var node)) node.Button.Focus(FocusState.Programmatic);
        else scroll.Focus(FocusState.Programmatic); // nobody is chosen until the person chooses
    }

    private void Dispose()
    {
        if (disposed) return;
        disposed = true;
        service.Changed -= Schedule;
        SuperDropSeams.Refreshed -= Schedule;
    }

    private void Schedule()
    {
        if (disposed || scheduled) return;
        scheduled = true;
        root.DispatcherQueue.TryEnqueue(() =>
        {
            scheduled = false;
            if (disposed) return;
            try { Render(); }
            catch (Exception e) { window.Services.Log.Write("superdrop render failed: " + e); }
        });
    }

    // ---- drawing

    private void Render()
    {
        var page = service.Settings.Page;
        switcher.SelectedItem = switcher.Items.FirstOrDefault(i => (SuperDropPage)i.Tag == page) ?? switcher.Items.First();
        scroll.Visibility = page == SuperDropPage.Map ? Visibility.Visible : Visibility.Collapsed;
        list.Element.Visibility = page == SuperDropPage.List ? Visibility.Visible : Visibility.Collapsed;
        if (history is not null) history.Element.Visibility = page == SuperDropPage.History ? Visibility.Visible : Visibility.Collapsed;
        RenderCards();
        RenderNotice();
        if (page == SuperDropPage.History) history?.Render();
        if (page == SuperDropPage.List) list.Render();
        else if (loaded) RenderMap();
    }

    private void RenderCards()
    {
        var made = SuperDropSeams.TopCards.Items.Select(c => (c.Id, Element: c.Create(window))).Where(c => c.Element is not null).ToList();
        cards.Children.Clear();
        foreach (var (id, element) in made)
        {
            AutomationProperties.SetAutomationId(element!, "superdrop.card:" + id);
            cards.Children.Add(element!);
        }
        footer.Children.Clear();
        foreach (var made2 in SuperDropSeams.Footer.Items.Select(c => c.Create(window)).Where(e => e is not null)) footer.Children.Add(made2!);
    }

    private string? noticeDrawn;
    private double autoOffset;

    private void RenderNotice()
    {
        // offers (order 20 and up) wait while a card, the checklist or the history is in the way
        var inTheWay = cards.Children.Count > 0 || service.Settings.Page == SuperDropPage.History;
        var notices = service.OwnNotices().Concat(SuperDropSeams.PostedNotices).Where(n => !inTheWay || n.Order < 20).OrderBy(n => n.Order).ToList();
        NoticeShown = notices.FirstOrDefault()?.Id;
        NoticesWaiting = notices.Skip(1).Select(n => n.Id).ToList();
        if (notices.FirstOrDefault() is not { } notice) { noticeHost.Child = null; noticeHost.Visibility = Visibility.Collapsed; noticeDrawn = null; return; }
        var noticeFacts = $"{notice.Id}|{notice.Text}|{string.Join(',', notice.Buttons.Select(b => b.Id + b.Title))}|{root.ActualTheme}";
        if (noticeFacts == noticeDrawn && noticeHost.Child is not null) return;
        noticeDrawn = noticeFacts;
        noticeHost.Visibility = Visibility.Visible;
        var row = new Grid { ColumnSpacing = 12 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(SuperDropLook.Glyph(root, notice.Glyph, 18, "TextFillColorSecondaryBrush"));
        var text = new TextBlock
        {
            Text = notice.Text, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center,
            Foreground = SuperDropLook.Brush(root, "TextFillColorPrimaryBrush"),
        };
        AutomationProperties.SetAutomationId(text, notice.Id + ".text");
        Grid.SetColumn(text, 1);
        row.Children.Add(text);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        foreach (var action in notice.Buttons)
        {
            var button = new Button { Content = action.Title };
            AutomationProperties.SetAutomationId(button, action.Id);
            var run = action.Run;
            button.Click += (_, _) => run();
            buttons.Children.Add(button);
        }
        if (notice.Dismiss is { } dismiss)
        {
            var close = new Button { Content = new FontIcon { Glyph = "\uE711", FontSize = 12 }, Padding = new Thickness(8, 6, 8, 6) };
            AutomationProperties.SetAutomationId(close, notice.Id + ".dismiss");
            AutomationProperties.SetName(close, "Hide this");
            ToolTipService.SetToolTip(close, "Hide this");
            close.Click += (_, _) => dismiss();
            buttons.Children.Add(close);
        }
        Grid.SetColumn(buttons, 2);
        row.Children.Add(buttons);
        var card = new Border
        {
            Child = row, Padding = new Thickness(14, 10, 10, 10), CornerRadius = new CornerRadius(8),
            Background = SuperDropLook.Brush(root, "CardBackgroundFillColorDefaultBrush"),
            BorderBrush = SuperDropLook.Brush(root, "CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1),
        };
        AutomationProperties.SetAutomationId(card, "superdrop.notice:" + notice.Id);
        AutomationProperties.SetName(card, notice.Text);
        noticeHost.Child = card;
    }

    /// <summary>The notice on show and the ones waiting behind it, for the test state.</summary>
    public string? NoticeShown { get; private set; }
    public IReadOnlyList<string> NoticesWaiting { get; private set; } = [];

    private void RenderMap()
    {
        var views = service.Peers;
        var roomW = scroll.ActualWidth > 50 ? scroll.ActualWidth : 900;
        var roomH = scroll.ActualHeight > 50 ? scroll.ActualHeight : 520;
        var rings = SuperDropMapPlan.Rings(views.Select(p => (p.Slot, p.Placement ?? p.LayoutPlace)));
        shrink = SuperDropMapPlan.Shrink(rings, roomW, roomH);
        var geometry = new SuperDropArrangement(shrink);
        service.Geometry = geometry;
        var need = SuperDropMapPlan.Need(rings, shrink);
        var width = Math.Max(roomW - 20, need.Width);
        var height = Math.Max(roomH - 4, need.Height);
        canvas.Width = width;
        canvas.Height = height;
        var overflows = need.Height > roomH;
        centre = (width / 2, SuperDropMapPlan.TopMargin + (height - SuperDropMapPlan.TopMargin - SuperDropMapPlan.BottomMargin) / 2);

        // the rings and the empty card are redrawn; the nodes stay the same elements (the one with the keyboard keeps it)
        foreach (var old in decor) canvas.Children.Remove(old);
        decor.Clear();
        me ??= new SuperDropMeView(window, service);
        me.Update(root);
        Canvas.SetLeft(me.Element, centre.Cx - SuperDropArrangement.MeWidth / 2);
        Canvas.SetTop(me.Element, centre.Cy - 48);
        if (!canvas.Children.Contains(me.Element)) canvas.Children.Add(me.Element);

        var alive = new HashSet<SuperDropId>();
        foreach (var peer in views)
        {
            alive.Add(peer.Id);
            if (!nodes.TryGetValue(peer.Id, out var node))
            {
                node = new SuperDropNodeView(window, service, this);
                nodes[peer.Id] = node;
            }
            node.Update(peer, root, service.Selected == peer.Id);
            var point = service.PointOf(peer, geometry);
            node.Place(centre.Cx + point.X, centre.Cy + point.Y);
            if (!canvas.Children.Contains(node.Element)) canvas.Children.Add(node.Element);
        }
        foreach (var gone in nodes.Keys.Where(k => !alive.Contains(k)).ToList())
        {
            canvas.Children.Remove(nodes[gone].Element);
            nodes.Remove(gone);
        }

        // not room enough for the whole map under the cards and the notice: the rings are as small as the words allow, and the view starts where this PC's block is whole
        // (scrolling is the last resort; the middle, and every name beside it, is never what is hidden)
        if (overflows)
        {
            var offset = Math.Max(0, centre.Cy + 140 - roomH);
            if (scroll.VerticalOffset < 1 || Math.Abs(scroll.VerticalOffset - autoOffset) < 1)
            {
                autoOffset = offset;
                scroll.DispatcherQueue.TryEnqueue(() => scroll.ChangeView(null, offset, null, true));
            }
        }
        else autoOffset = 0;

        // the rings stop short of the discs and their words (they run behind nothing)
        var blocks = new List<Windows.Foundation.Rect>
        {
            new(centre.Cx - SuperDropArrangement.MeWidth / 2 - 6, centre.Cy - 52, SuperDropArrangement.MeWidth + 12, 178),
        };
        foreach (var node in nodes.Values) blocks.Add(new(node.Left - 6, node.Top - 6, SuperDropArrangement.NodeWidth + 12, 128));
        for (var ring = 1; ring <= rings; ring++)
        {
            var radii = geometry.Radii(ring);
            var piece = new List<Windows.Foundation.Point>();
            void Flush()
            {
                // a leftover piece shorter than about 24 px is a stray dash, not a ring
                var length = 0.0;
                for (var i = 1; i < piece.Count; i++) length += Math.Sqrt(Math.Pow(piece[i].X - piece[i - 1].X, 2) + Math.Pow(piece[i].Y - piece[i - 1].Y, 2));
                if (piece.Count > 1 && length >= 24)
                {
                    var line = new Polyline { Stroke = SuperDropLook.Brush(root, SuperDropLook.IsHighContrast ? "TextFillColorPrimaryBrush" : "ControlStrokeColorDefaultBrush"), StrokeThickness = 1, IsHitTestVisible = false };
                    foreach (var point in piece) line.Points.Add(point);
                    Canvas.SetZIndex(line, -1);
                    canvas.Children.Add(line);
                    decor.Add(line);
                }
                piece = [];
            }
            for (var degree = 0; degree <= 360; degree += 2)
            {
                var angle = degree * Math.PI / 180;
                var point = new Windows.Foundation.Point(centre.Cx + radii.X * Math.Sin(angle), centre.Cy - radii.Y * Math.Cos(angle));
                if (blocks.Any(r => r.Contains(point))) Flush();
                else piece.Add(point);
            }
            Flush();
        }

        if (views.Count == 0)
        {
            var card = new StackPanel { Spacing = 4, Width = 460, Padding = new Thickness(20, 14, 20, 14), HorizontalAlignment = HorizontalAlignment.Center };
            card.Children.Add(SuperDropLook.Text(root, SuperDropMapText.LookingForComputers, "SubtitleTextBlockStyle"));
            card.Children.Add(SuperDropLook.Text(root, service.Problem ?? service.TransportProblem ?? SuperDropMapText.OpenOnAnother, "BodyTextBlockStyle", "TextFillColorSecondaryBrush"));
            var holder = new Border
            {
                Child = card, CornerRadius = new CornerRadius(10), Width = 460,
                Background = SuperDropLook.Brush(root, "CardBackgroundFillColorDefaultBrush"),
                BorderBrush = SuperDropLook.Brush(root, "CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1),
            };
            AutomationProperties.SetAutomationId(holder, "superdrop.empty");
            AutomationProperties.SetName(holder, SuperDropMapText.LookingForComputers);
            Canvas.SetLeft(holder, centre.Cx - 230);
            Canvas.SetTop(holder, centre.Cy + 150);
            canvas.Children.Add(holder);
            decor.Add(holder);
        }
    }

    // ---- what the nodes ask of the map

    internal (double Cx, double Cy) Centre => centre;
    internal double Shrink => shrink;
    internal Canvas Canvas => canvas;

    /// <summary>Selecting a computer: ring it, tell the service (the commands act on it).</summary>
    internal void Select(SuperDropId? id)
    {
        service.Selected = id;
        foreach (var peer in service.Peers)
            if (nodes.TryGetValue(peer.Id, out var node)) node.Update(peer, root, peer.Id == id);
        service.RefreshViews();
    }

    /// <summary>Arrow keys walk the computers: the nearest one in that direction, else the next or previous in reading order.</summary>
    internal void Walk(SuperDropId from, VirtualKey key)
    {
        var geometry = new SuperDropArrangement(shrink);
        var peers = service.Peers.ToList();
        var here = peers.First(p => p.Id == from);
        var origin = service.PointOf(here, geometry);
        (double X, double Y) direction = key switch { VirtualKey.Left => (-1, 0), VirtualKey.Right => (1, 0), VirtualKey.Up => (0, -1), _ => (0, 1) };
        var best = peers.Where(p => p.Id != from).Select(p =>
        {
            var at = service.PointOf(p, geometry);
            var dx = at.X - origin.X;
            var dy = at.Y - origin.Y;
            var along = dx * direction.X + dy * direction.Y;
            var across = Math.Abs(dx * direction.Y - dy * direction.X);
            return (Peer: p, Along: along, Score: along > 0 && across <= along * 1.6 ? Math.Sqrt(dx * dx + dy * dy) : double.MaxValue);
        }).Where(p => p.Score < double.MaxValue).OrderBy(p => p.Score).FirstOrDefault();
        SuperDropPeerView? target = best.Peer;
        if (target is null)
        {
            var index = peers.FindIndex(p => p.Id == from);
            var next = key is VirtualKey.Left or VirtualKey.Up ? index - 1 : index + 1;
            target = next >= 0 && next < peers.Count ? peers[next] : null;
        }
        if (target is null) return;
        Select(target.Id);
        if (nodes.TryGetValue(target.Id, out var node)) node.Button.Focus(FocusState.Keyboard);
    }

    /// <summary>A computer was let go at a point of the canvas: the service finds it a free place and remembers it.</summary>
    internal void Dropped(SuperDropId id, double canvasX, double canvasY)
    {
        var geometry = new SuperDropArrangement(shrink);
        var wanted = geometry.PlacementAt(new SuperDropPoint(canvasX - centre.Cx, canvasY - centre.Cy));
        service.Place(id, wanted, geometry);
    }

    /// <summary>Whether a node is on the canvas and where its disc is (window coordinates are the test's business: this is canvas points).</summary>
    internal IReadOnlyDictionary<SuperDropId, SuperDropNodeView> Nodes => nodes;
    internal SuperDropMeView? Me => me;
}

/// <summary>This PC in the middle: picture, name, "This PC · ID", who can see it, and its address.</summary>
internal sealed class SuperDropMeView
{
    private readonly WindowContext window;
    private readonly SuperDropService service;
    private readonly StackPanel stack = new() { Width = SuperDropArrangement.MeWidth, Spacing = 2 };

    public SuperDropMeView(WindowContext window, SuperDropService service)
    {
        this.window = window;
        this.service = service;
        AutomationProperties.SetAutomationId(stack, "superdrop.me");
        stack.IsTabStop = false;
        stack.RightTapped += (_, args) => { args.Handled = true; SuperDropMenus.ForMe(window, service).ShowAt(stack, args.GetPosition(stack)); };
    }

    public FrameworkElement Element => stack;

    private string? drawn;

    public void Update(FrameworkElement scope)
    {
        if (service.MyId is not { } id) { stack.Children.Clear(); return; }
        // drawn again only when something it shows changed: a press that straddles a redraw would never become a click
        var facts = $"{id.Text}|{service.MyName}|{service.Profile.Colour}|{SuperDropMapText.VisibilityText(service.VisibilityState)}|{service.MyAddressText}|{scope.ActualTheme}|{SuperDropSeams.Version}";
        if (facts == drawn) return;
        drawn = facts;
        stack.Children.Clear();
        var icon = new SuperDropIdenticon(id, service.Profile.Colour);
        var disc = SuperDropLook.Disc(scope, SuperDropLook.Identicon(scope, icon, 11), 96, selected: false);
        stack.Children.Add(disc);
        var name = SuperDropLook.Text(scope, service.MyName, "BodyStrongTextBlockStyle");
        name.FontSize = 16;
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        name.MaxLines = 1;
        AutomationProperties.SetAutomationId(name, "superdrop.me.name");
        stack.Children.Add(name);
        stack.Children.Add(SuperDropLook.Text(scope, SuperDropMapText.MeSubtitle(id), "CaptionTextBlockStyle", "TextFillColorSecondaryBrush"));
        var state = service.VisibilityState;
        var stateText = SuperDropMapText.VisibilityText(state);
        var line = SuperDropLook.Text(scope, stateText, "CaptionTextBlockStyle",
            state.Mode == SuperDropVisibility.Everyone ? "TextFillColorSecondaryBrush" : "SystemFillColorCautionBrush");
        line.MaxWidth = 300;
        AutomationProperties.SetAutomationId(line, "superdrop.me.state");
        stack.Children.Add(line);
        if (service.MyAddressText is { } address)
        {
            var text = SuperDropLook.Text(scope, "Address: " + address, "CaptionTextBlockStyle", "TextFillColorSecondaryBrush");
            AutomationProperties.SetAutomationId(text, "superdrop.me.address");
            ToolTipService.SetToolTip(text, "Type this address on the other computer to connect to this one.");
            stack.Children.Add(text);
        }
        AutomationProperties.SetName(stack, SuperDropMapText.MeLabel(service.MyName, id, stateText));
    }
}

/// <summary>One computer on the map: a button holding its picture and words, so it can be reached by keyboard, pointer and Narrator alike.</summary>
internal sealed class SuperDropNodeView
{
    private readonly WindowContext window;
    private readonly SuperDropService service;
    private readonly SuperDropMapView map;
    private readonly Canvas holder = new() { Width = 0, Height = 0 };
    private bool pressed, dragging;
    private Windows.Foundation.Point start, offset;
    private SuperDropId id = null!;
    private SuperDropPeerView? current;
    private string? drawn;

    public Button Button { get; } = new()
    {
        Padding = new Thickness(0), BorderThickness = new Thickness(0), Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent),
        HorizontalContentAlignment = HorizontalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Top, MinWidth = 0, MinHeight = 0,
    };

    public SuperDropNodeView(WindowContext window, SuperDropService service, SuperDropMapView map)
    {
        this.window = window;
        this.service = service;
        this.map = map;
        Button.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(OnPressed), true);
        Button.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler(OnMoved), true);
        Button.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler(OnReleased), true);
        Button.Click += (_, _) =>
        {
            if (dragging) return;
            if (service.Peer(id) is { } here && SuperDropSeams.NodeClicked?.Invoke(window, here) == true) return;
            map.Select(id);
        };
        SuperDropSeams.DecorateNode?.Invoke(window, Button, () => service.Peer(id));
        Button.GotFocus += (_, _) => { if (Button.FocusState == FocusState.Keyboard && service.Selected != id) map.Select(id); };
        Button.KeyDown += OnKeyDown;
        // a Button does not open its ContextFlyout for a right-click by itself in every case: asked for here, shown where the pointer is
        Button.RightTapped += (_, args) =>
        {
            if (current is null) return;
            args.Handled = true;
            map.Select(id);
            SuperDropMenus.ForPeer(window, service, current).ShowAt(Button, args.GetPosition(Button));
        };
    }

    public FrameworkElement Element => Button;
    public double Left { get; private set; }
    public double Top { get; private set; }

    public void Place(double centreX, double centreY)
    {
        Left = centreX - SuperDropArrangement.NodeWidth / 2;
        Top = centreY - 38;
        Canvas.SetLeft(Button, Left);
        Canvas.SetTop(Button, Top);
    }

    public void Update(SuperDropPeerView peer, FrameworkElement scope, bool selected)
    {
        id = peer.Id;
        current = peer;
        var facts = $"{peer.Name}|{peer.Subtitle}|{peer.Label}|{peer.Trusted}|{peer.Blocked}|{peer.Offline}|{peer.AnotherNetwork}|{peer.LookalikeOf}|{peer.LastSeenText}|{peer.CanSend}|{peer.WhyNot}|{peer.ReachedThrough}|{peer.Hello.Colour}|{selected}|{scope.ActualTheme}|{SuperDropSeams.Version}";
        if (facts == drawn) return;
        drawn = facts;
        Button.Tag = peer.Id;
        var grey = peer.Offline || peer.AnotherNetwork || peer.Blocked;
        var stack = new StackPanel { Width = SuperDropArrangement.NodeWidth, Spacing = 2 };
        var icon = new SuperDropIdenticon(peer.Id, peer.Hello.Colour);
        stack.Children.Add(SuperDropLook.Disc(scope, SuperDropLook.Identicon(scope, icon, 8, grey), 76, selected, dashed: peer.AnotherNetwork));
        var nameRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, HorizontalAlignment = HorizontalAlignment.Center };
        var name = SuperDropLook.Text(scope, peer.Name, "BodyStrongTextBlockStyle", grey ? "TextFillColorSecondaryBrush" : "TextFillColorPrimaryBrush");
        name.MaxWidth = 126;
        name.MaxLines = 1;
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        AutomationProperties.SetAutomationId(name, "superdrop.peer.name:" + peer.Id.Text);
        nameRow.Children.Add(name);
        if (peer.Trusted) nameRow.Children.Add(SuperDropLook.TrustedMark(scope));
        stack.Children.Add(nameRow);
        stack.Children.Add(SuperDropLook.Text(scope, peer.Subtitle, "CaptionTextBlockStyle", "TextFillColorSecondaryBrush"));
        void Line(string text, string id, string brush = "TextFillColorSecondaryBrush")
        {
            var block = SuperDropLook.Text(scope, text, "CaptionTextBlockStyle", brush);
            block.MaxWidth = 280;
            AutomationProperties.SetAutomationId(block, id + ":" + peer.Id.Text);
            stack.Children.Add(block);
        }
        var waits = SuperDropExchanges.For(window.Services).HasWaitingTransfer(peer.Id); // a transfer waits for it: only the words of the transfer
        if (peer.Blocked) Line(SuperDropMapText.Blocked, "superdrop.blocked", "SystemFillColorCriticalBrush");
        if (peer.LookalikeOf is { } twin) Line(SuperDropTrustText.LookalikeWarning(twin), "superdrop.lookalike", "SystemFillColorCautionBrush");
        if (peer.AnotherNetwork) Line(SuperDropMapText.OnAnotherNetwork, "superdrop.another-network");
        else if (peer.ReachedThrough is not null) Line(SuperDropPassOnText.ReachedThrough(peer.ReachedThrough == "another computer" ? "another computer" : peer.ReachedThrough), "superdrop.reached");
        else if (peer.LastSeenText is { } seen && !waits) Line(seen, "superdrop.last-seen");
        if (!peer.CanSend && peer.WhyNot is { } why && !peer.Blocked && !waits) Line(why, "superdrop.offline-reason");
        foreach (var contribution in SuperDropSeams.NodeBelow.Items)
            if (contribution.Create(new SuperDropNodeContext(window, peer)) is { } extra)
            {
                extra.HorizontalAlignment = HorizontalAlignment.Center;
                stack.Children.Add(extra);
            }
        Button.Content = stack;
        AutomationProperties.SetAutomationId(Button, "superdrop.peer:" + peer.Id.Text);
        AutomationProperties.SetName(Button, peer.Label);
        ToolTipService.SetToolTip(Button, "ID " + peer.Id.Text);
        current = peer;
        Button.Opacity = peer.Blocked ? 0.7 : 1;
    }

    // ---- the keyboard

    private void OnKeyDown(object sender, KeyRoutedEventArgs args)
    {
        switch (args.Key)
        {
            case VirtualKey.Left or VirtualKey.Right or VirtualKey.Up or VirtualKey.Down:
                var control = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
                if (control) return; // Ctrl+Shift+arrows move the computer: the command's key, run before this
                args.Handled = true;
                map.Walk(id, args.Key);
                break;
            case VirtualKey.Enter:
                args.Handled = true;
                if (service.Peer(id) is { } chosen && SuperDropSeams.NodeClicked?.Invoke(window, chosen) == true) break;
                _ = SuperDropActions.SendAsync(window, service, id);
                break;
            case VirtualKey.Escape:
                args.Handled = true;
                map.Select(null);
                break;
        }
    }

    // ---- the pointer: a press that moves more than a few points drags the computer (§17.2)

    private void OnPressed(object sender, PointerRoutedEventArgs args)
    {
        var point = args.GetCurrentPoint(map.Canvas);
        if (!point.Properties.IsLeftButtonPressed) return;
        pressed = true;
        dragging = false;
        start = point.Position;
        offset = new Windows.Foundation.Point(point.Position.X - Left, point.Position.Y - Top);
    }

    private void OnMoved(object sender, PointerRoutedEventArgs args)
    {
        if (!pressed) return;
        var at = args.GetCurrentPoint(map.Canvas).Position;
        if (!dragging && Math.Abs(at.X - start.X) + Math.Abs(at.Y - start.Y) < 6) return;
        if (!dragging)
        {
            dragging = true;
            Button.CapturePointer(args.Pointer);
        }
        Left = at.X - offset.X;
        Top = at.Y - offset.Y;
        Canvas.SetLeft(Button, Left);
        Canvas.SetTop(Button, Top);
        args.Handled = true;
    }

    private void OnReleased(object sender, PointerRoutedEventArgs args)
    {
        if (!pressed) return;
        pressed = false;
        if (!dragging) return;
        Button.ReleasePointerCaptures();
        var centreX = Left + SuperDropArrangement.NodeWidth / 2;
        var centreY = Top + 38;
        map.Dropped(id, centreX, centreY);
        // the Click that follows the release is not a choice
        Button.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => dragging = false);
    }
}
