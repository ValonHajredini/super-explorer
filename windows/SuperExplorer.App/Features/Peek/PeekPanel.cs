using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;
using Windows.Foundation;

namespace SuperExplorer.App.Features.Peek;

/// <summary>
/// The peek window of one tab (Mac Q1's Quick Look panel, for Windows): a large floating panel over the file area that shows the selection
/// (nothing selected = the folder the pane shows) and follows it while the arrows move it. The picture comes from the preview pane's
/// renderers; a file none of them claims goes to Windows' own preview handler (<c>IPreviewHandler</c>), then to the info card. The panel
/// never takes the keyboard — the file view keeps it, so the arrows, type-to-select and Space all stay the view's.
/// </summary>
internal sealed class PeekPanel
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<WindowContext, PeekPanel> All = [];
    public static PeekPanel? For(WindowContext window) => All.TryGetValue(window, out var found) ? found : null;

    private readonly WindowContext window;
    private readonly Grid overlay = new() { Visibility = Visibility.Collapsed };
    private readonly Border panel = new();
    private readonly TextBlock title = new();
    private readonly TextBlock subtitle = new();
    private readonly ContentHost content = new();
    private readonly Grid slot = new() { Background = null };
    private readonly Microsoft.UI.Dispatching.DispatcherQueue queue = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
    private readonly DispatcherTimer watch = new() { Interval = TimeSpan.FromMilliseconds(250) };

    private bool open, disposed, queued;
    private IPreviewRenderer? renderer;
    private string? rendererId;
    private PreviewHandlerHost? handler;
    private FileEntry? shown;
    private IReadOnlyList<FileEntry> selection = [];
    private PeekSource source = PeekSource.Card;
    private int generation;
    private string handlerNote = "";

    // for the test state
    private int opens, closes, follows;
    private (int X, int Y, int W, int H) handlerBounds;

    public PeekPanel(WindowContext window)
    {
        this.window = window;
        All.Add(window, this);
        Build();
        window.WhenClosed(() =>
        {
            disposed = true;
            watch.Stop();
            Detach();
            Release();
        });
        window.ContentArea!.SizeChanged += (_, _) => { if (open) Layout(); };
        panel.SizeChanged += (_, _) => { if (open) Request(); };
    }

    public FrameworkElement Element => overlay;
    public bool IsOpen => open;
    public FileEntry? Subject => shown;

    // MARK: building

    private void Build()
    {
        AutomationProperties.SetAutomationId(overlay, "peek.overlay");

        panel.HorizontalAlignment = HorizontalAlignment.Left;
        panel.VerticalAlignment = VerticalAlignment.Top;
        panel.BorderThickness = new Thickness(1);
        panel.CornerRadius = new CornerRadius(8);
        panel.Background = (Brush)Application.Current.Resources["SolidBackgroundFillColorBaseBrush"];
        panel.BorderBrush = (Brush)Application.Current.Resources["SurfaceStrokeColorDefaultBrush"];
        panel.Shadow = new ThemeShadow();
        panel.Translation = new System.Numerics.Vector3(0, 0, 48);
        AutomationProperties.SetAutomationId(panel, "peek.window");
        AutomationProperties.SetName(panel, "Peek");

        var grid = new Grid { Padding = new Thickness(16, 10, 16, 14), RowSpacing = 8 };
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var header = new Grid { ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var names = new StackPanel { Spacing = 0 };
        title.FontSize = 16;
        title.FontWeight = Microsoft.UI.Text.FontWeights.SemiBold;
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        AutomationProperties.SetAutomationId(title, "peek.title");
        subtitle.Opacity = 0.7;
        subtitle.TextTrimming = TextTrimming.CharacterEllipsis;
        AutomationProperties.SetAutomationId(subtitle, "peek.subtitle");
        names.Children.Add(title);
        names.Children.Add(subtitle);
        header.Children.Add(names);

        var close = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 12 }, IsTabStop = false, Padding = new Thickness(8, 6, 8, 6),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0),
        };
        AutomationProperties.SetAutomationId(close, "peek.close");
        AutomationProperties.SetName(close, "Close peek");
        ToolTipService.SetToolTip(close, "Close (Space or Esc)");
        close.Click += (_, _) => Close();
        Grid.SetColumn(close, 1);
        header.Children.Add(close);
        grid.Children.Add(header);

        AutomationProperties.SetAutomationId(content, "peek.content");
        slot.HorizontalAlignment = HorizontalAlignment.Stretch;
        slot.VerticalAlignment = VerticalAlignment.Stretch;
        AutomationProperties.SetAutomationId(slot, "peek.handler-slot");
        Grid.SetRow(content, 1);
        grid.Children.Add(content);
        panel.Child = grid;
        overlay.Children.Add(panel);
    }

    // MARK: opening, closing, following

    public void Toggle()
    {
        if (open) Close();
        else Open();
    }

    public void Open()
    {
        if (open || disposed || window.IsClosed) return;
        open = true;
        opens++;
        overlay.Visibility = Visibility.Visible;
        var model = window.Model;
        model.SelectionChanged += OnModelChanged;
        model.PaneChanged += OnModelChanged;
        model.ActivePaneChanged += OnModelChanged;
        watch.Tick += OnWatch;
        watch.Start();
        Layout();
        Sync();
    }

    public void Close()
    {
        if (!open) return;
        open = false;
        closes++;
        watch.Stop();
        Detach();
        generation++;
        Release();
        overlay.Visibility = Visibility.Collapsed;
        shown = null;
        // the file view had the keyboard all along; this only makes sure after a click on the close button
        window.FocusActivePane?.Invoke();
    }

    private void Detach()
    {
        var model = window.Model;
        model.SelectionChanged -= OnModelChanged;
        model.PaneChanged -= OnModelChanged;
        model.ActivePaneChanged -= OnModelChanged;
        watch.Tick -= OnWatch;
    }

    private void OnModelChanged(PaneId _) => Request();

    private void Request()
    {
        if (queued || disposed || !open) return;
        queued = true;
        queue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Normal, () =>
        {
            queued = false;
            if (open && !disposed && !window.IsClosed) Sync();
        });
    }

    /// <summary>Its tab is not the showing one, or the window is minimised: peek goes (it never lingers over a window nobody looks at).</summary>
    private void OnWatch(object? sender, object e)
    {
        if (AudienceGone()) { Close(); return; }
        PlaceHandler();
    }

    private bool AudienceGone()
    {
        if (!overlay.IsLoaded) return true;
        for (DependencyObject? d = overlay; d != null; d = VisualTreeHelper.GetParent(d))
            if (d is UIElement { Visibility: not Visibility.Visible } && !ReferenceEquals(d, overlay)) return true;
        if (window.Host is { } host)
            if (host.AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter { State: Microsoft.UI.Windowing.OverlappedPresenterState.Minimized } || !host.AppWindow.IsVisible) return true;
        return false;
    }

    /// <summary>The panel is most of the file area, centred on it.</summary>
    private void Layout()
    {
        var area = window.ContentArea!;
        if (area.ActualWidth <= 0 || area.ActualHeight <= 0) return;
        var (width, height) = PeekRules.Size(area.ActualWidth, area.ActualHeight);
        var origin = area.TransformToVisual(overlay).TransformPoint(new Point(0, 0));
        panel.Width = width;
        panel.Height = height;
        panel.Margin = new Thickness(origin.X + (area.ActualWidth - width) / 2, origin.Y + (area.ActualHeight - height) / 2, 0, 0);
    }

    // MARK: what is shown

    private void Sync()
    {
        var active = window.Model.ActivePane;
        selection = window.Model.SelectedEntries(active.Id);
        var entry = selection.Count > 0 ? selection[0] : FolderStandIn(active.Path);
        var same = shown != null && PathUtil.Same(shown.Path, entry.Path);
        if (!same && shown != null) follows++;
        Show(entry, folderOfPane: selection.Count == 0);
    }

    private void Show(FileEntry entry, bool folderOfPane)
    {
        var contributions = window.Registry.PreviewRenderers.Items;
        var scores = contributions.Select(c => Safe(() => c.Match(entry))).ToList();
        var best = entry.IsDirectory ? null : PreviewMatch.Best(scores);
        var id = best is { } i ? contributions[i].Id : "";
        var wantsHandler = best == null && !entry.IsDirectory && entry.Size != 0 && PreviewHandlerHost.FindHandler(entry.Path) != null;
        var target = PeekRules.Choose(best == null ? 0 : scores[best.Value], wantsHandler);
        var wantedId = target switch { PeekSource.Renderer => id, PeekSource.ShellHandler => "handler", _ => "card" };

        var title2 = PeekRules.Title(entry.Name.Length > 0 ? entry.Name : entry.Path, selection.Count);
        if (title.Text != title2) title.Text = title2;
        var count = folderOfPane ? window.Model.Entries(window.Model.ActivePane.Id).Entries.Count : (int?)null;
        subtitle.Text = PreviewText.Subtitle(entry.Kind, entry.IsDirectory, entry.Size, count);

        if (shown != null && PathUtil.Same(shown.Path, entry.Path) && wantedId == CurrentId)
        {
            // the same file: leave the picture alone unless the file changed on disk
            if (PreviewRendererLifetime.Decide(true, shown, entry) == PreviewRendererLifetime.Step.Keep) { shown = entry; return; }
            if (renderer != null && Safe(() => renderer.Update(entry) ? 1 : 0) == 1) { shown = entry; return; }
        }

        generation++;
        Release();
        shown = entry;
        source = target;
        handlerNote = "";
        switch (target)
        {
            case PeekSource.Renderer:
                try
                {
                    renderer = contributions[best!.Value].Make(new PreviewRendererContext(window, entry));
                    rendererId = id;
                    content.Children.Add(renderer.Element);
                    return;
                }
                catch (Exception error)
                {
                    window.Services.Log.Write($"peek renderer {id} failed: {error.Message}");
                    source = PeekSource.Card;
                    break;
                }
            case PeekSource.ShellHandler:
                content.Children.Add(slot);
                rendererId = "handler";
                _ = TryHandlerAsync(entry, generation);
                return;
        }
        ShowCard(entry);
    }

    private string? CurrentId => rendererId;

    private void ShowCard(FileEntry entry)
    {
        source = PeekSource.Card;
        content.Children.Clear();
        renderer = new CardRenderer(window, [entry]);
        rendererId = "card";
        content.Children.Add(renderer.Element);
    }

    /// <summary>The handler needs its window to be on screen first: wait for the slot's layout, then make it; a failure is the card.</summary>
    private async Task TryHandlerAsync(FileEntry entry, int asked)
    {
        for (var wait = 0; wait < 40 && (slot.ActualWidth < 2 || slot.ActualHeight < 2 || !slot.IsLoaded); wait++) await Task.Delay(25);
        if (asked != generation || !open || disposed) return;
        var bounds = SlotBounds();
        PreviewHandlerHost? made = null;
        if (window.Host is { } host && bounds != null)
            made = PreviewHandlerHost.TryCreate(entry.Path, host.Handle, bounds.Value.X, bounds.Value.Y, bounds.Value.W, bounds.Value.H);
        if (asked != generation || !open || disposed)
        {
            made?.Dispose();
            return;
        }
        if (made == null)
        {
            handlerNote = "the handler would not show this file";
            ShowCard(entry);
            return;
        }
        handler = made;
        handlerBounds = bounds!.Value;
        window.Services.Log.Write($"peek handler {made.Name} for {entry.Path}");
    }

    /// <summary>The slot in the parent window's client pixels.</summary>
    private (int X, int Y, int W, int H)? SlotBounds()
    {
        if (slot.XamlRoot is not { } root || slot.ActualWidth < 1 || slot.ActualHeight < 1) return null;
        var scale = root.RasterizationScale;
        var topLeft = slot.TransformToVisual(null).TransformPoint(new Point(0, 0));
        return ((int)Math.Round(topLeft.X * scale), (int)Math.Round(topLeft.Y * scale),
            (int)Math.Round(slot.ActualWidth * scale), (int)Math.Round(slot.ActualHeight * scale));
    }

    private void PlaceHandler()
    {
        if (handler == null || SlotBounds() is not { } bounds || bounds == handlerBounds) return;
        handlerBounds = bounds;
        handler.SetBounds(bounds.X, bounds.Y, bounds.W, bounds.H);
    }

    private void Release()
    {
        var oldRenderer = renderer;
        var oldHandler = handler;
        renderer = null;
        handler = null;
        rendererId = null;
        content.Children.Clear();
        try { oldRenderer?.Dispose(); }
        catch (Exception error) { window.Services.Log.Write($"peek renderer dispose failed: {error.Message}"); }
        try { oldHandler?.Dispose(); }
        catch (Exception error) { window.Services.Log.Write($"peek handler dispose failed: {error.Message}"); }
    }

    private static FileEntry FolderStandIn(string path) => new()
    {
        Path = path, Name = PathUtil.IsRoot(path) ? path : PathUtil.Name(path), IsDirectory = true, Kind = PathUtil.IsRoot(path) ? "Local Disk" : "File folder",
    };

    private static T Safe<T>(Func<T> ask) where T : struct
    {
        try { return ask(); }
        catch (Exception) { return default; }
    }

    // MARK: for tests and commands

    public object Describe() => new
    {
        open,
        source = open ? source.ToString().ToLowerInvariant() : null,
        renderer = open ? rendererId : null,
        path = open ? shown?.Path : null,
        title = open ? title.Text : null,
        subtitle = open ? subtitle.Text : null,
        selected = selection.Count,
        width = open ? Math.Round(panel.ActualWidth, 1) : 0,
        height = open ? Math.Round(panel.ActualHeight, 1) : 0,
        handler = handler == null ? null : new { clsid = handler.Clsid.ToString("B"), name = handler.Name, drawn = handler.HasDrawn, bounds = new { x = handlerBounds.X, y = handlerBounds.Y, w = handlerBounds.W, h = handlerBounds.H } },
        handlerNote,
        rendererState = open ? renderer?.TestState : null,
        opens,
        closes,
        follows,
    };
}
