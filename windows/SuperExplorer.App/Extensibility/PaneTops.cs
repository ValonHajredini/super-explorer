using Microsoft.UI.Xaml;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Extensibility;

/// <summary>
/// A strip above a pane's view, inside the pane (the "Open here" launcher bar, the groups strip, a split pane's header). The strips are
/// stacked by <c>Order</c> (lower first, so nearer the top) and the pane's view fills what is left. <c>Create</c> may answer null for a
/// pane that has no such strip; a strip hides itself (no height) when it has nothing to say.
/// </summary>
public sealed record PaneTopContribution(string Id, int Order, Func<PaneContext, FrameworkElement?> Create) : IContribution;
