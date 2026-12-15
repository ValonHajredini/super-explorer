using Microsoft.UI.Xaml;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Extensibility;

/// <summary>A strip above a pane's view, inside the pane (the pane header, the launcher bar, the groups). Null = none for this pane.</summary>
public sealed record PaneTopContribution(string Id, int Order, Func<PaneContext, FrameworkElement?> Create) : IContribution;
