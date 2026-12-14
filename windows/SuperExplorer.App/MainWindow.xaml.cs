using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App;

public sealed partial class MainWindow : Window
{
    public MainWindow()
    {
        InitializeComponent();
        Title = AppInfo.Name;
        ApplyBackdrop();
        Root.ActualThemeChanged += (_, _) => ApplyTitleBarTheme();
        Root.Loaded += (_, _) => ApplyTitleBarTheme();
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
