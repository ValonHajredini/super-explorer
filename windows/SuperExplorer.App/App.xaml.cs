using Microsoft.UI.Xaml;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App;

public partial class App : Application
{
#if SE_TEST_SEAMS
    private const bool TestSeams = true;
    private E2E.E2EDriver? driver;
#else
    private const bool TestSeams = false; // a release build ignores every SE_* variable and has no test driver in it
#endif
    private readonly AppServices services = new(Program.Environment ?? AppEnvironment.FromProcess(TestSeams));
    private Features.Tabs.WindowManager? windows;

    public App()
    {
        InitializeComponent();
        // a pinned look (tests) is the app's too: brushes looked up in Application.Resources follow the APP's theme, not the window's
        if (services.Environment.IsE2E && services.Environment.Appearance is { } look)
            RequestedTheme = look == Appearance.Dark ? ApplicationTheme.Dark : ApplicationTheme.Light;
        UnhandledException += (_, e) => services.Log.Write($"unhandled: {e.Exception}");
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        Features.OpenFromOutside.OutsideRequests.Shared.Recording = services.Environment.IsE2E;
        var registry = new AppRegistry();
        var features = FeatureLoader.Load(registry);
        services.Log.Write("features: " + string.Join(", ", features));
        var refused = registry.RefusedIds.ToList();
        System.Diagnostics.Debug.Assert(refused.Count == 0, "two features share an id: " + string.Join(", ", refused));

        windows = new Features.Tabs.WindowManager(services, registry);
#if SE_TEST_SEAMS
        if (services.Environment is { IsE2E: true, E2ESocketPath: { } pipe })
        {
            driver = new E2E.E2EDriver(pipe, services, registry, features, windows); // it sees every window and tab
            driver.Start();
        }
#endif
        _ = StartAsync(windows);
    }

    private async Task StartAsync(Features.Tabs.WindowManager manager)
    {
        try { await manager.StartAsync(); }
        catch (Exception error)
        {
            services.Log.Write($"launch failed: {error}");
            Exit(); // an app without a window would only linger
        }
    }
}
