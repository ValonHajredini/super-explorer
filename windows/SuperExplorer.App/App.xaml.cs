using Microsoft.UI.Xaml;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App;

public partial class App : Application
{
    private readonly AppServices services = new(AppEnvironment.FromProcess());
    private MainWindow? window;

    public App()
    {
        InitializeComponent();
        UnhandledException += (_, e) => services.Log.Write($"unhandled: {e.Exception}");
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        var registry = new AppRegistry();
        services.Log.Write("features: " + string.Join(", ", FeatureLoader.Load(registry)));
        var refused = registry.RefusedIds.ToList();
        System.Diagnostics.Debug.Assert(refused.Count == 0, "two features share an id: " + string.Join(", ", refused));

        var model = new BrowserModel(new BrowserState(services.Environment.StartPath), services.Directories, LogicalNameComparer.Instance);
        window = new MainWindow(new WindowContext(model, registry, services));
        // a test's window never takes the keyboard from whatever the developer is doing
        if (services.Environment.IsE2E) window.AppWindow.Show(activateWindow: false);
        else window.Activate();
    }
}
