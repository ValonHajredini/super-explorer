using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Foundation;
using Windows.Graphics.Imaging;

namespace SuperExplorer.App.Features.DragDrop;

/// <summary>What is drawn under the pointer while files are dragged: the first file's icon and name, and how many there are.</summary>
internal static class DragImage
{
    /// <summary>Sets the drag's picture. Answers "WxH" of what was drawn, or null when the stock picture of the element stays.</summary>
    public static async Task<string?> SetAsync(WindowContext window, FrameworkElement list,
        Microsoft.UI.Xaml.DragStartingEventArgs args, IReadOnlyList<string> paths, int count)
    {
        try
        {
            if (VisualTreeHelper.GetParent(list) is not Panel host) return null;
            var first = paths[0];
            var isDirectory = Directory.Exists(PathUtil.Extended(first));
            window.Services.Icons.TryCached(first, isDirectory, out var icon);
            icon ??= await window.Services.Icons.LoadAsync(first, isDirectory);

            var card = new Grid
            {
                Padding = new Thickness(6, 4, 8, 4), ColumnSpacing = 6, HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(-6000, 0, 0, 0), IsHitTestVisible = false,
                Background = (Brush)Application.Current.Resources["SolidBackgroundFillColorBaseBrush"],
                BorderBrush = (Brush)Application.Current.Resources["ControlStrokeColorDefaultBrush"], BorderThickness = new Thickness(1),
            };
            card.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            card.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            card.Children.Add(new Image { Width = 16, Height = 16, Source = icon, VerticalAlignment = VerticalAlignment.Center });
            var name = new TextBlock
            {
                Text = count > 1 ? $"{PathUtil.Name(first)}  +{count - 1}" : PathUtil.Name(first), MaxWidth = 220,
                TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center, FontSize = 12,
            };
            Grid.SetColumn(name, 1);
            card.Children.Add(name);
            host.Children.Add(card);
            try
            {
                card.UpdateLayout();
                var render = new RenderTargetBitmap();
                await render.RenderAsync(card);
                if (render.PixelWidth == 0 || render.PixelHeight == 0) return null;
                var pixels = await render.GetPixelsAsync();
                using var bitmap = SoftwareBitmap.CreateCopyFromBuffer(pixels, BitmapPixelFormat.Bgra8, render.PixelWidth,
                    render.PixelHeight, BitmapAlphaMode.Premultiplied);
                args.DragUI.SetContentFromSoftwareBitmap(bitmap, new Point(12, 12));
                return $"{render.PixelWidth}x{render.PixelHeight}";
            }
            finally { host.Children.Remove(card); }
        }
        catch (Exception error)
        {
            window.Services.Log.Write($"drag image: {error.Message}");
            return null;
        }
    }
}
