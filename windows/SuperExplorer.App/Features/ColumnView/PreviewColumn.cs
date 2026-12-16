using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Features.IconView;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.ColumnView;

/// <summary>The last column for a selected file: its picture, its name and kind, size and dates.</summary>
internal sealed class PreviewColumn : Grid
{
    public const double Width_ = 280;
    private readonly WindowContext window;
    private readonly Image picture = new() { Stretch = Stretch.Uniform, MaxHeight = 220, HorizontalAlignment = HorizontalAlignment.Center };
    private readonly TextBlock name = Line(FontWeights.SemiBold, wrap: true), kind = Line(), size = Line(), created = Line(), modified = Line();
    private CancellationTokenSource? loading;

    public PreviewColumn(WindowContext window)
    {
        this.window = window;
        Width = Width_;
        Padding = new Thickness(16);
        AutomationProperties.SetAutomationId(this, "columns.preview");
        AutomationProperties.SetName(this, "Preview");
        AutomationProperties.SetAutomationId(picture, "columns.preview.picture");
        AutomationProperties.SetName(picture, "Picture");
        AutomationProperties.SetAutomationId(name, "columns.preview.name");
        AutomationProperties.SetAutomationId(kind, "columns.preview.kind");
        AutomationProperties.SetAutomationId(size, "columns.preview.size");
        AutomationProperties.SetAutomationId(created, "columns.preview.created");
        AutomationProperties.SetAutomationId(modified, "columns.preview.modified");
        var panel = new StackPanel { Spacing = 4 };
        picture.Margin = new Thickness(0, 0, 0, 12);
        foreach (var e in new UIElement[] { picture, name, kind, size, created, modified }) panel.Children.Add(e);
        Children.Add(new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
    }

    public FileEntry? Entry { get; private set; }
    public bool HasPicture { get; private set; }
    public bool HasThumbnail { get; private set; }

    private static TextBlock Line(Windows.UI.Text.FontWeight? weight = null, bool wrap = false) => new()
    {
        TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis, FontWeight = weight ?? FontWeights.Normal,
        IsTextSelectionEnabled = false,
    };

    public string Texts => string.Join("|", name.Text, kind.Text, size.Text, created.Text, modified.Text);
    public (string Name, string Kind, string Size, string Created, string Modified) Describe() =>
        (name.Text, kind.Text, size.Text, created.Text, modified.Text);

    public void Show(FileEntry entry)
    {
        if (Entry == entry) return;
        var same = Entry != null && PathUtil.Same(Entry.Path, entry.Path);
        Entry = entry;
        name.Text = entry.Name;
        kind.Text = entry.Kind;
        size.Text = entry.Size is { } bytes ? Formatting.FormatSize(bytes) : "";
        size.Visibility = size.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        created.Text = entry.Created is { } c ? "Created: " + Formatting.FormatDate(c.ToLocalTime()) : "";
        modified.Text = entry.Modified is { } m ? "Modified: " + Formatting.FormatDate(m.ToLocalTime()) : "";
        created.Visibility = created.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        modified.Visibility = modified.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (!same)
        {
            picture.Source = null;
            HasPicture = HasThumbnail = false;
        }
        _ = LoadAsync(entry);
    }

    private async Task LoadAsync(FileEntry entry)
    {
        loading?.Cancel();
        var mine = loading = new CancellationTokenSource();
        try
        {
            var scale = XamlRoot?.RasterizationScale ?? 1;
            var service = IconViewState.Thumbnails(window);
            var pixels = (int)Math.Round(256 * scale);
            var thumbnail = service.ThumbnailAsync(entry, pixels, mine.Token);
            if (!thumbnail.IsCompleted && picture.Source == null)
            {
                var icon = await IconViewState.IconAsync(window, entry, pixels, mine.Token);
                if (mine.IsCancellationRequested) return;
                if (picture.Source == null && icon != null) { picture.Source = icon; HasPicture = true; }
            }
            var made = await thumbnail;
            if (mine.IsCancellationRequested) return;
            if (made != null)
            {
                picture.MaxWidth = made.Width / scale;
                picture.Source = IconViewState.Bitmap(made);
                HasPicture = HasThumbnail = true;
                return;
            }
            var own = await IconViewState.IconAsync(window, entry, pixels, mine.Token);
            if (mine.IsCancellationRequested || own == null) return;
            picture.MaxWidth = double.PositiveInfinity;
            picture.Source = own;
            HasPicture = true;
            HasThumbnail = false;
        }
        catch (OperationCanceledException) { }
        catch (Exception error) { window.Services.Log.Write($"no preview picture for {entry.Path}: {error.Message}"); }
    }

    public void Release()
    {
        loading?.Cancel();
        picture.Source = null;
    }
}
