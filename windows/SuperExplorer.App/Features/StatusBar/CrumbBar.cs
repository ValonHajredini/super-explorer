using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.Foundation;

namespace SuperExplorer.App.Features.StatusBar;

/// <summary>
/// The one selected item's path in the middle of the status bar: every folder a button that goes there (the folder you came from
/// stays selected, like Up), the item itself plain text. Folders that do not fit go behind a "…", from the left.
/// </summary>
public sealed partial class CrumbBar : StackPanel
{
    private const double IconSize = 14;

    private sealed record Part(StackPanel Element, TextBlock Label);

    private readonly WindowContext window;
    private readonly Action changed;
    private readonly Button more;
    // one menu for good, its lines made again only when they differ: a fit while it is up must not close it
    private readonly MenuFlyout menu = new();
    private int inMenu;
    private readonly StackPanel moreItem;
    private readonly List<Part> parts = []; // folders from the drive down, then the item
    private IReadOnlyList<Crumb> folders = [];
    private string? shown;
    private double available;
    private int hidden;

    internal CrumbBar(WindowContext window, Action changed)
    {
        this.window = window;
        this.changed = changed;
        Orientation = Orientation.Horizontal;
        Spacing = 2;
        HorizontalAlignment = HorizontalAlignment.Center;
        VerticalAlignment = VerticalAlignment.Center;
        // the bar is as high as its text: the buttons must not make it taller
        Margin = new Thickness(0, -3, 0, -3);

        more = Flat(new TextBlock { Text = "…", FontSize = 12 });
        AutomationProperties.SetAutomationId(more, "status.crumbs.collapsed");
        AutomationProperties.SetName(more, "Folders further up");
        moreItem = WithSeparator(more);
        more.Flyout = menu;
        // a button measured before it was loaded has no size yet
        more.Loaded += (_, _) => changed();
        Loaded += (_, _) => changed();
    }

    public bool HasPath => parts.Count > 0;

    /// <summary>The path of <paramref name="entry"/>, or nothing; <paramref name="drive"/> names its root.</summary>
    public void Show(FileEntry? entry, string? drive)
    {
        var key = entry == null ? null : entry.Path + "|" + drive;
        if (key == shown) return;
        shown = key;
        hidden = 0;
        inMenu = 0;
        menu.Items.Clear();
        parts.Clear();
        Children.Clear();
        folders = [];
        if (entry == null) return;

        var crumbs = Crumb.Of(PathUtil.Parent(entry.Path)).ToList();
        if (drive != null && crumbs.Count > 0) crumbs[0] = crumbs[0] with { Label = drive };
        folders = crumbs;
        Children.Add(moreItem);
        moreItem.Visibility = Visibility.Collapsed;
        foreach (var crumb in crumbs)
        {
            var label = Label(crumb.Label);
            var button = Flat(Row(Icon(crumb.Path, isDirectory: true, isLink: false), label));
            AutomationProperties.SetAutomationId(button, "status.crumb:" + crumb.Path);
            AutomationProperties.SetName(button, crumb.Label);
            ToolTipService.SetToolTip(button, crumb.Path);
            var target = crumb.Path;
            button.Click += (_, _) => Go(target);
            button.Loaded += (_, _) => changed();
            var item = WithSeparator(button);
            parts.Add(new Part(item, label));
            Children.Add(item);
        }
        var name = Label(entry.Name);
        AutomationProperties.SetAutomationId(name, "status.crumbs.name");
        var last = Row(Icon(entry.Path, entry.IsDirectory, entry.IsLink), name);
        parts.Add(new Part(last, name));
        Children.Add(last);
    }

    private void Go(string folder)
    {
        if (shown == null) return;
        var path = shown[..shown.IndexOf('|')];
        var parts = PathUtil.Components(path);
        var depth = PathUtil.Components(folder).Count;
        var child = folder;
        if (depth < parts.Count) child = PathUtil.Combine(folder, parts[depth]);
        // the keyboard leaves the button before the button goes
        window.FocusActivePane?.Invoke();
        _ = window.Model.NavigateAsync(window.Model.ActivePane.Id, folder, select: [child]);
    }

    /// <summary>Shortens the path from the left until it fits in <paramref name="width"/>.</summary>
    public void Fit(double width)
    {
        available = width;
        MaxWidth = Math.Max(0, width);
        if (parts.Count == 0) return;
        var widths = new double[parts.Count];
        for (var i = 0; i < parts.Count; i++)
        {
            parts[i].Label.MaxWidth = double.PositiveInfinity;
            widths[i] = Measure(parts[i].Element);
        }
        var ellipsis = Measure(moreItem);
        hidden = CrumbFit.HiddenCount(widths, width, Spacing, ellipsis);
        for (var i = 0; i < parts.Count; i++) parts[i].Element.Visibility = i < hidden ? Visibility.Collapsed : Visibility.Visible;
        moreItem.Visibility = hidden > 0 ? Visibility.Visible : Visibility.Collapsed;
        FillMenu();

        // even the folder and the item may be too much: their names are cut
        var shownParts = parts.Skip(hidden).ToList();
        var total = shownParts.Select((_, i) => widths[hidden + i]).Sum() + Spacing * (shownParts.Count - 1)
                    + (hidden > 0 ? ellipsis + Spacing : 0);
        if (total <= width + CrumbFit.Slack || shownParts.Count == 0) return;
        var chrome = total - shownParts.Sum(p => p.Label.DesiredSize.Width);
        var each = Math.Max(16, (width - chrome) / shownParts.Count);
        foreach (var part in shownParts) part.Label.MaxWidth = each;
    }

    /// <summary>The folders behind the "…", the nearest first.</summary>
    private void FillMenu()
    {
        if (inMenu == hidden) return;
        inMenu = hidden;
        menu.Items.Clear();
        for (var i = hidden - 1; i >= 0; i--)
        {
            var crumb = folders[i];
            var line = new MenuFlyoutItem { Text = crumb.Label };
            AutomationProperties.SetAutomationId(line, "status.crumb-menu:" + crumb.Path);
            line.Click += (_, _) => Go(crumb.Path);
            menu.Items.Add(line);
        }
    }

    private static double Measure(FrameworkElement element)
    {
        element.Visibility = Visibility.Visible;
        element.InvalidateMeasure();
        element.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        return element.DesiredSize.Width;
    }

    private static TextBlock Label(string text) => new()
    {
        Text = text, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"], TextWrapping = TextWrapping.NoWrap,
        TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
    };

    private Image Icon(string path, bool isDirectory, bool isLink)
    {
        var image = new Image { Width = IconSize, Height = IconSize, VerticalAlignment = VerticalAlignment.Center };
        _ = LoadAsync();
        return image;

        async Task LoadAsync()
        {
            var icons = window.Services.Icons;
            image.Source = PathUtil.IsRoot(path) ? await icons.LoadOwnAsync(path) : await icons.LoadAsync(path, isDirectory, isLink);
        }
    }

    private static StackPanel Row(Image icon, TextBlock label) =>
        new() { Orientation = Orientation.Horizontal, Spacing = 4, Children = { icon, label } };

    private static Button Flat(UIElement content)
    {
        var button = new Button
        {
            Content = content, Padding = new Thickness(4, 1, 4, 1), MinWidth = 0, MinHeight = 0,
            BorderThickness = new Thickness(0), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
        return button;
    }

    private static StackPanel WithSeparator(Button button) => new()
    {
        Orientation = Orientation.Horizontal, Spacing = 2,
        Children =
        {
            button,
            new TextBlock
            {
                Text = "›", FontSize = 12, VerticalAlignment = VerticalAlignment.Center,
                Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
            },
        },
    };

    public object Describe() => new
    {
        folders = folders.Select(f => f.Label).ToList(),
        hidden,
        available,
        shownPath = shown?[..shown.IndexOf('|')],
    };
}
