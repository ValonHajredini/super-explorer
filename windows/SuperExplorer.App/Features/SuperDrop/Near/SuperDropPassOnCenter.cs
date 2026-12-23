using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Services;

namespace SuperExplorer.App.Features.SuperDrop;

public static class SuperDropPassOnFeature { public static void Register(AppRegistry app) { } }

public sealed class SuperDropPassOnCenter
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<AppServices, SuperDropPassOnCenter> All = [];
    public static SuperDropPassOnCenter For(AppServices services) => All.GetValue(services, _ => new SuperDropPassOnCenter());
    public object TestState() => new { };
}
