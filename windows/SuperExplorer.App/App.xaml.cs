using Microsoft.UI.Xaml;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App;

public partial class App : Application
{
#if SE_TEST_SEAMS
    private const bool TestSeams = true;
    private E2E.E2EDriver? driver;
#else
    private const bool TestSeams = false; // a release build ignores every SE_* variable and has no test driver in it
#endif
    private readonly AppServices services = new(AppEnvironment.FromProcess(TestSeams));
    private MainWindow? window;

    public App()
    {
        InitializeComponent();
        UnhandledException += (_, e) => services.Log.Write($"unhandled: {e.Exception}");
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        var registry = new AppRegistry();
        var features = FeatureLoader.Load(registry);
        services.Log.Write("features: " + string.Join(", ", features));
        var refused = registry.RefusedIds.ToList();
        System.Diagnostics.Debug.Assert(refused.Count == 0, "two features share an id: " + string.Join(", ", refused));

        var model = new BrowserModel(new BrowserState(services.Environment.StartPath), services.Directories, LogicalNameComparer.Instance);
        var context = new WindowContext(model, registry, services);
        window = new MainWindow(context);
#if SE_TEST_SEAMS
        if (services.Environment is { IsE2E: true, E2ESocketPath: { } pipe })
        {
            driver = new E2E.E2EDriver(pipe, services, registry, features);
            driver.Track(window, context); // every window the driver can see
            driver.Start();
        }
#endif
        // a test's window never takes the keyboard from whatever the developer is doing
        if (services.Environment.IsE2E) window.AppWindow.Show(activateWindow: false);
        else window.Activate();
    }
}
