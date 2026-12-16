using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Navigation;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.UI.ViewManagement;

namespace SuperExplorer.App.Chrome;

/// <summary>
/// One pane: the strips contributed to <c>PaneTops</c> (in order) above the pane's view — the first matching pane override, else the
/// view registered for the pane's view mode — and, while the tab is split, a frame round the pane that has the keyboard. A click or
/// the keyboard going into the pane makes it the active one.
/// </summary>
public sealed class PaneHost : IDisposable
{
    private readonly Grid view = new();
    private readonly StackPanel tops = new() { Orientation = Orientation.Vertical };
    private readonly Border frame = new() { IsHitTestVisible = false, BorderThickness = new Thickness(2) };
    private readonly PaneContext context;
    /// <summary>The strips that are about files: a terminal pane has none of them.</summary>
    private readonly List<Border> fileStrips = [];
    private string? currentId;
    private IPaneView? current;
    private bool disposed;

    /// <summary>The pane's whole UI; the grid of panes places it.</summary>
    public Grid Element { get; } = new();
    public PaneId Id => context.PaneId;

    public PaneHost(WindowContext window, PaneId pane)
    {
        context = new PaneContext(window, pane);
        Element.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Element.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        Element.Children.Add(tops);
        Grid.SetRow(view, 1);
        Element.Children.Add(view);
        Grid.SetRowSpan(frame, 2);
        Element.Children.Add(frame);
        foreach (var strip in window.Registry.PaneTops.Items)
            if (strip.Create(context) is { } element)
            {
                var holder = new Border { Child = element };
                tops.Children.Add(holder);
                if (strip.Id != "split.header") fileStrips.Add(holder);
            }

        window.Model.PaneChanged += OnPaneChanged;
        window.Model.ActivePaneChanged += OnActiveChanged;
        window.Model.LayoutChanged += MarkActive;
        // a click anywhere in the pane (the empty space, a strip) and the keyboard going into it both make it the active pane
        Element.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => Activate()), handledEventsToo: true);
        // not while the grid is settling: XAML moves the focus about as panes are made and removed (a restored tab would end up on the last
        // pane to load, not the saved one); a click is its own, PointerPressed
        Element.GotFocus += (_, _) => { if (PaneGrid.For(window)?.IsSettling != true) Activate(); };
        _ = new ScrollKeeper(window, pane, () => current as IScrollStateful, view.DispatcherQueue);
        Show();
        MarkActive();
    }

    private void OnPaneChanged(PaneId id)
    {
        if (id == context.PaneId) Show();
    }

    private void OnActiveChanged(PaneId id) => MarkActive();

    private void Activate()
    {
        if (!disposed) context.Window.Model.ActivatePane(context.PaneId);
    }

    /// <summary>Gives the keyboard to the pane's view.</summary>
    public void FocusContent() => current?.FocusContent();

    /// <summary>True when the keyboard is inside this pane.</summary>
    public bool HasKeyboard
    {
        get
        {
            if (Element.XamlRoot == null) return false;
            for (var at = FocusManager.GetFocusedElement(Element.XamlRoot) as DependencyObject; at != null; at = VisualTreeHelper.GetParent(at))
                if (ReferenceEquals(at, Element)) return true;
            return false;
        }
    }

    /// <summary>True while the pane's frame is drawn (a split tab, this pane active).</summary>
    public bool IsMarked => frame.BorderBrush != null && frame.Visibility == Visibility.Visible;

    private void MarkActive()
    {
        var model = context.Window.Model;
        var marked = model.ActiveTab.Panes.Count > 1 && model.ActiveTab.ActivePaneId == context.PaneId;
        frame.Visibility = marked ? Visibility.Visible : Visibility.Collapsed;
        // the user's accent colour, as the focus rectangle of a control is
        frame.BorderBrush = marked ? new SolidColorBrush(new UISettings().GetColorValue(UIColorType.Accent)) : null;
    }

    private void Show()
    {
        var registry = context.Window.Registry;
        var listsFolder = context.Pane.ListsFolder;
        foreach (var strip in fileStrips) strip.Visibility = listsFolder ? Visibility.Visible : Visibility.Collapsed;
        var replaced = listsFolder ? registry.PaneOverrides.Items.FirstOrDefault(o => o.Matches(context)) : null;
        var chosen = registry.Views[context.Pane.ViewMode] ?? registry.Views.Items[0];
        var id = replaced?.Id ?? chosen.Id;
        if (id == currentId) return; // the view that is up follows the model itself
        currentId = id;
        var made = current = replaced != null ? replaced.Create(context) : chosen.Create(context);
        view.Children.Clear();
        view.Children.Add(made.Element);
        // a view that appears in a pane that is not the active one must not take the keyboard from it
        if (context.Window.Model.ActiveTab.ActivePaneId == context.PaneId) made.FocusContent();
    }

    public void Dispose()
    {
        disposed = true;
        var model = context.Window.Model;
        model.PaneChanged -= OnPaneChanged;
        model.ActivePaneChanged -= OnActiveChanged;
        model.LayoutChanged -= MarkActive;
        view.Children.Clear(); // the view lets go of what it listens to
        tops.Children.Clear();
    }
}
