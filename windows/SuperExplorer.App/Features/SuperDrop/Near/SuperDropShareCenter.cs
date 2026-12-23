using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Services;

namespace SuperExplorer.App.Features.SuperDrop;

public static class SuperDropShareFeature { public static void Register(AppRegistry app) { } }

public sealed class SuperDropShareCenter
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<AppServices, SuperDropShareCenter> All = [];
    public static SuperDropShareCenter For(AppServices services) => All.GetValue(services, _ => new SuperDropShareCenter());
    public object TestState() => new { };
}
