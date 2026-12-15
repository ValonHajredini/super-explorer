using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.IconView;
using SuperExplorer.App.Features.Preview;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewImage;

/// <summary>
/// A picture in the pane: fitted to the room it has (never enlarged past 100 % by Fit), zoomed in steps of 25 % (Ctrl+wheel,
/// double-click = Fit and 100 %, View ▸ Zoom), turned a quarter at a time (the view, never the file), upright whatever the camera was
/// doing. A big picture is decoded in two passes, the second once the picture has rested on screen, and always at the size it is
/// drawn at. Everything decodes off the UI thread and is cancelled the moment the selection moves on.
/// </summary>
internal sealed class ImageRenderer : IPreviewRenderer, IPreviewZoomable, IPreviewRotatable
{
    private readonly WindowContext window;
    private readonly Grid root = new();
    private readonly ScrollViewer scroll = new();
    private readonly Grid area = new();
    private readonly Grid frame = new();
    private readonly Image image = new();
    private readonly TextBlock message = new();
    private readonly TextBlock status = new();
    private readonly Button fit, zoomOut, zoomIn, rotate;
    private FileEntry entry;
    private CancellationTokenSource cancel = new();
    private string state = "loading";
    private int naturalWidth, naturalHeight, bitmapSide, rotation, passes;
    private double? percent; // null = Fit
    private bool disposed, byShell;
    private string? error;

    public ImageRenderer(WindowContext window, FileEntry entry)
    {
        this.window = window;
        this.entry = entry;
        ImageDecoding.RendererMade();

        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        AutomationProperties.SetAutomationId(root, "preview.image");

        scroll.HorizontalScrollBarVisibility = ScrollBarVisibility.Auto;
        scroll.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
        scroll.ZoomMode = ZoomMode.Disabled;
        AutomationProperties.SetAutomationId(scroll, "preview.image.scroll");
        AutomationProperties.SetName(scroll, "Picture");
        image.Stretch = Stretch.Fill;
        image.RenderTransformOrigin = new Windows.Foundation.Point(0.5, 0.5);
        image.HorizontalAlignment = HorizontalAlignment.Center;
        image.VerticalAlignment = VerticalAlignment.Center;
        image.DoubleTapped += (_, e) => { ToggleFitAndActual(); e.Handled = true; };
        AutomationProperties.SetAutomationId(image, "preview.image.picture");
        AutomationProperties.SetName(image, entry.Name);
        frame.HorizontalAlignment = HorizontalAlignment.Center;
        frame.VerticalAlignment = VerticalAlignment.Center;
        frame.Children.Add(image);
        area.Children.Add(frame);
        scroll.Content = area;
        scroll.SizeChanged += (_, e) =>
        {
            area.MinWidth = Math.Max(0, e.NewSize.Width - 1);
            area.MinHeight = Math.Max(0, e.NewSize.Height - 1);
            Layout();
        };
        scroll.PointerWheelChanged += OnWheel;
        root.Children.Add(scroll);

        message.TextWrapping = TextWrapping.Wrap;
        message.TextAlignment = TextAlignment.Center;
        message.HorizontalAlignment = HorizontalAlignment.Center;
        message.VerticalAlignment = VerticalAlignment.Center;
        message.Margin = new Thickness(16);
        message.Opacity = 0.7;
        message.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(message, "preview.message");
        root.Children.Add(message);

        // the toolbar under the picture: "800 × 600 · Fit" and the four icon buttons
        var bar = new Grid { ColumnSpacing = 2, Margin = new Thickness(0, 4, 0, 0) };
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        for (var i = 0; i < 4; i++) bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        status.VerticalAlignment = VerticalAlignment.Center;
        status.Opacity = 0.7;
        status.TextTrimming = TextTrimming.CharacterEllipsis;
        AutomationProperties.SetAutomationId(status, "preview.image.status");
        bar.Children.Add(status);
        fit = Tool(bar, 1, "\uE73F", "Zoom to Fit", "preview.image.fit", ZoomToFit);
        zoomOut = Tool(bar, 2, "\uE71F", "Zoom Out", "preview.image.zoom-out", ZoomOut);
        zoomIn = Tool(bar, 3, "\uE8A3", "Zoom In", "preview.image.zoom-in", ZoomIn);
        rotate = Tool(bar, 4, "\uE7AD", "Rotate", "preview.image.rotate", Rotate);
        Grid.SetRow(bar, 1);
        root.Children.Add(bar);
        UpdateStatus();
        Load();
    }

    public FrameworkElement Element => root;

    private static Button Tool(Grid bar, int column, string glyph, string name, string id, Action run)
    {
        var button = new Button
        {
            Content = new FontIcon { Glyph = glyph, FontSize = 14 }, Padding = new Thickness(7, 5, 7, 5),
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

    // MARK: loading

    private void Load()
    {
        cancel.Cancel();
        cancel = new CancellationTokenSource();
        var token = cancel.Token;
        var asked = entry;
        _ = RunAsync();

        async Task RunAsync()
        {
            try
            {
                var quick = await ImageDecoding.QuickAsync(window, asked, token);
                if (token.IsCancellationRequested || disposed) return;
                Show(quick);
                // the detail waits until the picture has rested: stepping through photos at any quicker pace never pays for it
                if (quick.Plan.Count > 1)
                {
                    await Task.Delay(ImageDecodePlan.DetailDelayMilliseconds, token);
                    var detail = await ImageDecoding.DetailAsync(asked, quick.Plan[1], token);
                    if (token.IsCancellationRequested || disposed) return;
                    Show(detail);
                }
            }
            catch (OperationCanceledException) { }
            catch (Exception failure)
            {
                if (token.IsCancellationRequested || disposed) return;
                Fail(failure);
            }
        }
    }

    private void Show(ImageLoad load)
    {
        image.Source = IconViewState.Bitmap(load.Pixels);
        naturalWidth = load.NaturalWidth;
        naturalHeight = load.NaturalHeight;
        bitmapSide = load.LongSide;
        byShell = load.ByShell;
        passes++;
        state = "ready";
        error = null;
        message.Visibility = Visibility.Collapsed;
        scroll.Visibility = Visibility.Visible;
        Layout();
        UpdateStatus();
    }

    private void Fail(Exception failure)
    {
        state = "failed";
        error = failure.Message;
        naturalWidth = naturalHeight = 0;
        scroll.Visibility = Visibility.Collapsed;
        message.Text = failure is IOException { Message: var text } && text.Contains("not on this PC", StringComparison.Ordinal)
            ? "This picture is online only. Make it available on this PC to preview it."
            : "This picture can’t be shown. It may be damaged or in a format Windows can’t read.";
        message.Visibility = Visibility.Visible;
        UpdateStatus();
    }

    public bool Update(FileEntry changed)
    {
        entry = changed;
        AutomationProperties.SetName(image, changed.Name);
        Load(); // zoom, rotation and scroll are kept; the new picture replaces the old when it is there
        return true;
    }

    // MARK: zoom, rotation and layout

    private (double Width, double Height) Box => (Math.Max(1, scroll.ActualWidth - 2), Math.Max(1, scroll.ActualHeight - 2));

    private (double Width, double Height) Rotated => ImageZoom.RotatedSize((naturalWidth, naturalHeight), rotation);

    private double Scale => percent is { } p ? p / 100 : Finite(ImageZoom.FitScale(Box, Rotated), 1);

    private static double Finite(double value, double otherwise) => double.IsFinite(value) && value > 0 ? value : otherwise;

    /// <summary>The zoom as it is now, in percent (Fit's scale included).</summary>
    private double EffectivePercent => Scale * 100;

    private void Layout()
    {
        if (naturalWidth <= 0 || naturalHeight <= 0) return;
        var scale = Scale;
        image.Width = naturalWidth * scale;
        image.Height = naturalHeight * scale;
        var rotated = ImageZoom.RotatedSize((image.Width, image.Height), rotation);
        frame.Width = rotated.Width;
        frame.Height = rotated.Height;
        image.RenderTransform = rotation == 0 ? null : new RotateTransform { Angle = rotation };
        UpdateStatus();
    }

    private void UpdateStatus()
    {
        var dimensions = naturalWidth > 0 ? ImageZoom.Dimensions(naturalWidth, naturalHeight) : null;
        status.Text = state == "failed" ? "" : ImageZoom.Status(dimensions, percent);
        fit.Visibility = percent != null ? Visibility.Visible : Visibility.Collapsed;
        var ready = state == "ready";
        zoomIn.IsEnabled = zoomOut.IsEnabled = rotate.IsEnabled = ready;
    }

    private void SetPercent(double? next)
    {
        if (state != "ready") return;
        percent = next;
        Layout();
    }

    public void ZoomIn() => SetPercent(ImageZoom.StepZoom(EffectivePercent, 1));
    public void ZoomOut() => SetPercent(ImageZoom.StepZoom(EffectivePercent, -1));
    public void ZoomToFit() => SetPercent(null);
    public void ActualSize() => SetPercent(100);

    public void Rotate()
    {
        if (state != "ready") return;
        rotation = ImageZoom.RotateStep(rotation);
        Layout();
    }

    private void ToggleFitAndActual()
    {
        if (percent == null) ActualSize();
        else ZoomToFit();
    }

    private void OnWheel(object sender, PointerRoutedEventArgs e)
    {
        var control = InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        if (!control) return;
        var delta = e.GetCurrentPoint(scroll).Properties.MouseWheelDelta;
        if (delta > 0) ZoomIn();
        else if (delta < 0) ZoomOut();
        e.Handled = true;
    }

    public object? TestState => new
    {
        state, error, naturalWidth, naturalHeight, bitmapSide, passes, byShell, rotation,
        zoomPercent = percent, effectivePercent = Math.Round(EffectivePercent, 1), zoomLabel = ImageZoom.Label(percent),
        status = status.Text, shownWidth = Finite(Math.Round(image.Width, 1), 0), shownHeight = Finite(Math.Round(image.Height, 1), 0),
        boxWidth = Math.Round(scroll.ActualWidth, 1), boxHeight = Math.Round(scroll.ActualHeight, 1),
        message = message.Visibility == Visibility.Visible ? message.Text : null,
    };

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        cancel.Cancel();
        ImageDecoding.RendererLet();
        image.Source = null;
    }
}
