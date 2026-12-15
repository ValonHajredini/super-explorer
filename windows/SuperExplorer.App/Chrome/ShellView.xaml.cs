using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Chrome;

/// <summary>One tab's shell: menu bar, sidebar, pane, status bar. It only renders what the features registered.</summary>
public sealed partial class ShellView : UserControl
{
    private readonly WindowContext context;

    public ShellView(WindowContext context)
    {
        this.context = context;
        InitializeComponent();
        context.Root = Root;
        Root.RequestedTheme = context.Services.Environment.Appearance switch
        {
            Appearance.Light => ElementTheme.Light,
            Appearance.Dark => ElementTheme.Dark,
            _ => ElementTheme.Default,
        };
        Build();
    }

    /// <summary>Where the panes are (their minimum sizes make the window's).</summary>
    public FrameworkElement PaneArea => ContentRow;

    private void Build()
    {
        MenuBarBuilder.Build(Menu, context);
        foreach (var bar in context.Registry.TopBars.Items) TopBars.Children.Add(bar.Create(context));
        _ = new PaneGrid(Panes, context);
        context.StatusBar = StatusGrid;
        context.PreviewDock = PreviewDock;
        context.ContentArea = ContentRow;
        foreach (var item in context.Registry.StatusItems.Items)
            (item.Region switch { StatusRegion.Left => StatusLeft, StatusRegion.Center => (Panel)StatusCenter, _ => StatusRight })
                .Children.Add(item.Create(context));
        foreach (var overlay in context.Registry.Overlays.Items)
            if (overlay.Create(context) is { } element) Overlays.Children.Add(element);
        KeyRouter.Attach(Root, Panes, context);
        Features.ContextMenu.ContextMenus.Attach(Panes, context);
        context.Model.PaneChanged += id => context.Services.Log.Write(
            $"pane {context.Model.State.Pane(id)?.Path} {context.Model.Entries(id).State} {context.Model.Entries(id).Entries.Count}");
        _ = SidebarBuilder.BuildAsync(Sidebar, context);
        _ = context.Model.StartAsync();
    }
}
