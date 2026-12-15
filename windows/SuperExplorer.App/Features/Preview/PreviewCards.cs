using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Features.IconView;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Preview;

/// <summary>
/// The pane's own picture for what no renderer claims (and for a folder): the shell's thumbnail when the file has one, else its large
/// icon. For several items: the icons of the first three, stacked. The picture arrives off the UI thread; the icon of a type that was
/// seen before is there at once.
/// </summary>
internal sealed class CardRenderer : IPreviewRenderer
{
    private const int Shown = 3;

    private readonly WindowContext window;
    private readonly Grid root = new();
    private readonly CancellationTokenSource cancel = new();
    private IReadOnlyList<FileEntry> entries;

    public CardRenderer(WindowContext window, IReadOnlyList<FileEntry> entries)
    {
        this.window = window;
        this.entries = entries;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(root, "preview.card");
        Load();
    }

    public FrameworkElement Element => root;

    public bool Update(FileEntry entry)
    {
        entries = [entry];
        Load();
        return true;
    }

    public object? TestState => new { kind = "card", items = entries.Count, pictures = root.Children.OfType<Image>().Count(i => i.Source != null) };

    private void Load()
    {
        root.Children.Clear();
        var count = Math.Min(Shown, entries.Count);
        var thumbnails = IconViewState.Thumbnails(window);
        var token = cancel.Token;
        for (var i = 0; i < count; i++)
        {
            var entry = entries[i];
            var single = count == 1;
            var side = single ? 200 : 96;
            var image = new Image
            {
                Stretch = Microsoft.UI.Xaml.Media.Stretch.Uniform, MaxWidth = side, MaxHeight = side,
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                Margin = single ? new Thickness(0) : new Thickness((i - (count - 1) / 2.0) * 22, (i - (count - 1) / 2.0) * 10, 0, 0),
            };
            root.Children.Add(image);
            if (thumbnails.TryCachedIcon(entry, single ? 128 : 96, out var cached) && cached != null) image.Source = IconViewState.Bitmap(cached);
            _ = FillAsync(image, entry, single, thumbnails, token);
        }
    }

    private async Task FillAsync(Image image, FileEntry entry, bool single, Shell.ThumbnailService thumbnails, CancellationToken token)
    {
        try
        {
            Shell.IconPixels? pixels = null;
            if (single) pixels = await thumbnails.ThumbnailAsync(entry, 256, token); // null: the file has no picture of itself
            pixels ??= await thumbnails.IconAsync(entry, single ? 128 : 96, token);
            if (token.IsCancellationRequested || pixels == null) return;
            image.Source = IconViewState.Bitmap(pixels);
        }
        catch (OperationCanceledException) { }
        catch (Exception) { } // a shell extension that fails costs a picture, never the pane
    }

    public void Dispose() => cancel.Cancel();
}
