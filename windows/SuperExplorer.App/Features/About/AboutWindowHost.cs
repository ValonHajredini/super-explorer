using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.About;

/// <summary>The About window (one for the app). Its words are Core's <see cref="AboutInfo"/>, read from the build's stamp.</summary>
public static class AboutWindowHost
{
    private static Window? window;

    public static AboutInfo Info { get; } = AboutInfo.Of(typeof(AboutWindowHost).Assembly);
    public static bool IsOpen => window != null;
    public static nint Handle { get; private set; }

    public static void Show(AppServices services)
    {
        if (window != null)
        {
            if (!services.Environment.IsE2E) window.Activate();
            return;
        }
        var opened = new Window { Title = "About " + Info.Name };
        window = opened;
        Handle = WinRT.Interop.WindowNative.GetWindowHandle(opened);
        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "SuperExplorer.ico");
        opened.AppWindow.SetIcon(icon);
        WindowChrome.SetDefaultSize(Handle, 420, 380);
        if (opened.AppWindow.Presenter is Microsoft.UI.Windowing.OverlappedPresenter presenter)
        {
            presenter.IsResizable = false;
            presenter.IsMaximizable = false;
            presenter.IsMinimizable = false;
        }

        var stack = new StackPanel { Spacing = 8, Margin = new Thickness(32), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        stack.Children.Add(Text(Info.Name, "about.name", "TitleTextBlockStyle"));
        stack.Children.Add(Text(Info.VersionLine, "about.version", "BodyStrongTextBlockStyle"));
        stack.Children.Add(Text(Info.Tagline, "about.tagline", "BodyTextBlockStyle"));
        stack.Children.Add(Text(Info.Licence, "about.licence", "BodyTextBlockStyle"));
        var link = new HyperlinkButton
        {
            Content = "Read the licence",
            NavigateUri = new Uri(Info.LicenceUrl),
            HorizontalAlignment = HorizontalAlignment.Center,
        };
        AutomationProperties.SetAutomationId(link, "about.licence-link");
        AutomationProperties.SetName(link, "Read the licence");
        ToolTipService.SetToolTip(link, Info.LicenceUrl);
        stack.Children.Add(link);
        stack.Children.Add(Text(Info.Copyright, "about.copyright", "CaptionTextBlockStyle"));

        var root = new Grid { Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
        root.Children.Add(stack);
        AutomationProperties.SetAutomationId(root, "about");
        root.RequestedTheme = services_Theme();
        opened.Content = root;
        if (WindowChrome.IsWindows11OrNewer && MicaController.IsSupported()) opened.SystemBackdrop = new MicaBackdrop();
        else root.Background = (Brush)Application.Current.Resources["ApplicationPageBackgroundThemeBrush"];
        root.ActualThemeChanged += (_, _) => WindowChrome.SetDarkTitleBar(Handle, root.ActualTheme == ElementTheme.Dark);
        root.Loaded += (_, _) => WindowChrome.SetDarkTitleBar(Handle, root.ActualTheme == ElementTheme.Dark);
        opened.Closed += (_, _) => { window = null; Handle = 0; };
        if (services.Environment.IsE2E) opened.AppWindow.Show(activateWindow: false);
        else opened.Activate();

        ElementTheme services_Theme() => services.Environment.Appearance switch
        {
            Appearance.Light => ElementTheme.Light,
            Appearance.Dark => ElementTheme.Dark,
            _ => ElementTheme.Default,
        };
    }

    public static void CloseIfOpen() => window?.Close();

    private static TextBlock Text(string text, string id, string style)
    {
        var block = new TextBlock
        {
            Text = text,
            Style = (Style)Application.Current.Resources[style],
            TextWrapping = TextWrapping.Wrap,
            TextAlignment = TextAlignment.Center,
            IsTextSelectionEnabled = true,
        };
        AutomationProperties.SetAutomationId(block, id);
        return block;
    }
}
