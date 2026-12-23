using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Settings;

/// <summary>
/// The Settings window (one for the app): a list of pages on the left, the sections of the chosen page on the right. Pages and the
/// controls on them are contributions (<see cref="SettingsPageContribution"/>, <see cref="SettingsSectionContribution"/>), so the
/// features that own a setting put it there.
/// </summary>
public static class SettingsWindowHost
{
    private static Window? window;
    private static SettingsContext? context;
    private static FrameworkElement? root;
    private static string? page;
    private static readonly List<string> Pages = [];

    public static bool IsOpen => window != null;
    public static nint Handle { get; private set; }
    public static string? Page => page;
    public static IReadOnlyList<string> PageIds => Pages;

    /// <summary>Opens the window, or brings it forward and has its sections read again.</summary>
    public static void Show(AppServices services, AppRegistry registry, string? pageId = null)
    {
        if (window != null)
        {
            if (!services.Environment.IsE2E) window.Activate();
            context?.RaiseShown();
            Choose(pageId);
            return;
        }
        Build(services, registry);
        if (services.Environment.IsE2E) window!.AppWindow.Show(activateWindow: false); // a test never takes the keyboard
        else window!.Activate();
        context!.RaiseShown();
        Choose(pageId);
    }

    private static NavigationView? pageList;

    /// <summary>Shows the page with this id (a feature's "Name and colour…" opens Settings on its own page).</summary>
    private static void Choose(string? pageId)
    {
        if (pageId == null || pageList == null) return;
        if (pageList.MenuItems.OfType<NavigationViewItem>().FirstOrDefault(i => i.Tag as string == pageId) is { } item) pageList.SelectedItem = item;
    }

    /// <summary>The app is coming forward (a test says so; the window's own activation does it for a person).</summary>
    public static void CameForward() => context?.RaiseShown();

    public static void CloseIfOpen() => window?.Close();

    private static void Build(AppServices services, AppRegistry registry)
    {
        context = new SettingsContext(services, registry);
        var opened = new Window { Title = "Settings" };
        window = opened;
        Handle = WinRT.Interop.WindowNative.GetWindowHandle(opened);
        opened.AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "SuperExplorer.ico"));
        WindowChrome.SetDefaultSize(Handle, 780, 560);

        var content = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
        var navigation = new NavigationView
        {
            PaneDisplayMode = NavigationViewPaneDisplayMode.Left,
            IsSettingsVisible = false,
            IsBackButtonVisible = NavigationViewBackButtonVisible.Collapsed,
            IsPaneToggleButtonVisible = false,
            OpenPaneLength = 190,
            Content = content,
        };
        pageList = navigation;
        AutomationProperties.SetAutomationId(navigation, "settings.pages");
        AutomationProperties.SetName(navigation, "Settings pages");
        Pages.Clear();
        foreach (var contribution in registry.SettingsPages.Items)
        {
            var item = new NavigationViewItem { Content = contribution.Title, Tag = contribution.Id };
            AutomationProperties.SetAutomationId(item, "settings.page:" + contribution.Id);
            navigation.MenuItems.Add(item);
            Pages.Add(contribution.Id);
        }
        navigation.SelectionChanged += (_, args) =>
        {
            if (args.SelectedItem is NavigationViewItem { Tag: string id }) ShowPage(id, content, registry);
        };

        var grid = new Grid { Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
        grid.Children.Add(navigation);
        AutomationProperties.SetAutomationId(grid, "settings");
        root = grid;
        grid.RequestedTheme = services.Environment.Appearance switch
        {
            Appearance.Light => ElementTheme.Light,
            Appearance.Dark => ElementTheme.Dark,
            _ => ElementTheme.Default,
        };
        opened.Content = grid;
        if (WindowChrome.IsWindows11OrNewer && MicaController.IsSupported()) opened.SystemBackdrop = new MicaBackdrop();
        else grid.Background = (Brush)Application.Current.Resources["ApplicationPageBackgroundThemeBrush"];
        grid.ActualThemeChanged += (_, _) => WindowChrome.SetDarkTitleBar(Handle, grid.ActualTheme == ElementTheme.Dark);
        grid.Loaded += (_, _) => WindowChrome.SetDarkTitleBar(Handle, grid.ActualTheme == ElementTheme.Dark);

        opened.Activated += (_, args) =>
        {
            if (args.WindowActivationState != WindowActivationState.Deactivated) context?.RaiseShown();
        };
        opened.Closed += (_, _) =>
        {
            context?.RaiseClosed();
            window = null;
            context = null;
            root = null;
            page = null;
            pageList = null;
            Handle = 0;
        };
        if (navigation.MenuItems.FirstOrDefault() is NavigationViewItem first) navigation.SelectedItem = first;
    }

    private static void ShowPage(string id, ContentControl content, AppRegistry registry)
    {
        page = id;
        var title = registry.SettingsPages.Items.FirstOrDefault(p => p.Id == id)?.Title ?? id;
        var stack = new StackPanel { Spacing = 20, Margin = new Thickness(32, 8, 32, 24), MaxWidth = 640, HorizontalAlignment = HorizontalAlignment.Left };
        var heading = new TextBlock { Text = title, Style = (Style)Application.Current.Resources["TitleTextBlockStyle"] };
        AutomationProperties.SetAutomationId(heading, "settings.title");
        stack.Children.Add(heading);
        foreach (var section in registry.SettingsSections.Items.Where(s => s.PageId == id))
        {
            var element = section.Create(context!);
            AutomationProperties.SetAutomationId(element, "settings.section:" + section.Id);
            stack.Children.Add(element);
        }
        content.Content = new ScrollViewer { Content = stack, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }
}
