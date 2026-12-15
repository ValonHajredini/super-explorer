using System.Runtime.CompilerServices;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;

namespace SuperExplorer.App.Features.Vanished;

/// <summary>A folder deleted, renamed or moved behind the app's back: the pane follows it, or steps up, and says so.</summary>
public sealed class VanishedFeature : Feature
{
    private static readonly ConditionalWeakTable<WindowContext, VanishedHost> Hosts = [];

    /// <summary>The host of a window (null before its overlay was made).</summary>
    public static VanishedHost? For(WindowContext window) => Hosts.TryGetValue(window, out var host) ? host : null;

    public override void Register(AppRegistry app)
    {
        app.Overlays.Add(new OverlayContribution("vanished.host", 10, window =>
        {
            var host = new VanishedHost(window);
            Hosts.AddOrUpdate(window, host);
            var element = host.Element;
            element.Loaded += (_, _) => host.Start();
            return element;
        }));
        app.TestStates.Add(new TestStateContribution("vanished", 90, window => For(window)?.TestState));
    }
}
