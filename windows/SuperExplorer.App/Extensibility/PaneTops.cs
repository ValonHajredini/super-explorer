using Microsoft.UI.Xaml;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Extensibility;

/// <summary>A strip above a pane's view (the groups strip, the launcher bar). <see cref="Create"/> may answer null; the strips stack in <see cref="Order"/>, lowest first.</summary>
public sealed record PaneTopContribution(string Id, int Order, Func<PaneContext, FrameworkElement?> Create) : IContribution;
