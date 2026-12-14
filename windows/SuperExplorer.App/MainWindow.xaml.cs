using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Chrome;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App;

/// <summary>The window shell: menu bar, sidebar, pane, status bar. It only renders what the features registered.</summary>
public sealed partial class MainWindow : Window
{
    private readonly WindowContext context;

    public MainWindow(WindowContext context)
    {
        this.context = context;
        InitializeComponent();
        Title = AppInfo.Name;
        context.Root = Root;
        Root.RequestedTheme = context.Services.Environment.Appearance switch
        {
            Appearance.Light => ElementTheme.Light,
            Appearance.Dark => ElementTheme.Dark,
            _ => ElementTheme.Default,
        };
        ApplyBackdrop();
        Root.ActualThemeChanged += (_, _) => ApplyTitleBarTheme();
        Root.Loaded += (_, _) => ApplyTitleBarTheme();
        WindowChrome.SetDefaultSize(WinRT.Interop.WindowNative.GetWindowHandle(this), 1100, 700);
        Build();
    }

    private void Build()
    {
        MenuBarBuilder.Build(Menu, context);
        foreach (var bar in context.Registry.TopBars.Items) TopBars.Children.Add(bar.Create(context));
        // the title follows the folder
        context.Model.PaneChanged += _ => Title = $"{PathUtil.Name(context.Model.ActivePane.Path)} - {AppInfo.Name}";
        _ = new PaneHost(Panes, context, context.Model.ActivePane.Id);
        foreach (var item in context.Registry.StatusItems.Items)
            (item.Region == StatusRegion.Left ? StatusLeft : StatusRight).Children.Add(item.Create(context));
        KeyRouter.Attach(Root, Panes, context);
        context.Model.PaneChanged += id => context.Services.Log.Write(
            $"pane {context.Model.State.Pane(id)?.Path} {context.Model.Entries(id).State} {context.Model.Entries(id).Entries.Count}");
        _ = SidebarBuilder.BuildAsync(Sidebar, context);
        _ = context.Model.StartAsync();
    }

    /// <summary>Mica where the OS has it (Windows 11); the plain system background everywhere else.</summary>
    private void ApplyBackdrop()
    {
        if (!WindowChrome.IsWindows11OrNewer || !MicaController.IsSupported()) return;
        SystemBackdrop = new MicaBackdrop();
        Root.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    /// <summary>The system title bar follows the content's light / dark appearance.</summary>
    private void ApplyTitleBarTheme()
    {
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        WindowChrome.SetDarkTitleBar(hwnd, Root.ActualTheme == ElementTheme.Dark);
    }
}
