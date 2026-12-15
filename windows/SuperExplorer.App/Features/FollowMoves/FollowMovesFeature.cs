using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Follow;

/// <summary>Every tab of every window, for whatever has to reach all of them (follow a moved folder, redraw the Edit menu).</summary>
public static class Roster
{
    private static readonly List<WindowContext> Contexts = [];

    public static IReadOnlyList<WindowContext> All => Contexts;

    public static void Add(WindowContext window)
    {
        Contexts.Add(window);
        window.WhenClosed(() => Contexts.Remove(window));
    }

    /// <summary>The Edit menu's lines (Undo / Redo) read their words and state again, everywhere.</summary>
    public static void CommandStateChanged()
    {
        foreach (var window in Contexts.ToList()) window.RaiseCommandStateChanged();
    }
}

/// <summary>
/// "Follow moved folders": the app's <see cref="SuperExplorer.Core.FollowMoves"/> seam (a rename or move, an undo's or redo's too, tells everything
/// that keeps a path) is wired here, and the panes of every window follow through it. A store that keeps paths adds ONE
/// <c>services.FollowMoves.Register(…)</c> in its own feature (groups, the Drop Stack, favourites, launcher sets, the per-folder
/// view and sort memories already do).
/// </summary>
public sealed class FollowMovesFeature : Feature
{
    private static readonly ConditionalWeakTable<AppServices, object> Wired = [];

    /// <summary>Makes the seam work for these services: once, on the UI thread, before the first operation.</summary>
    public static void Ensure(AppServices services)
    {
        if (Wired.TryGetValue(services, out _)) return;
        Wired.Add(services, new object());
        var queue = DispatcherQueue.GetForCurrentThread();
        var follow = services.FollowMoves;
        follow.Post = action => queue.TryEnqueue(() => action());
        follow.OnOwnerThread = () => queue.HasThreadAccess;
        follow.Attach(services.Journal);
        follow.Register("panes",
            onMoves: (moves, entry) =>
            {
                foreach (var window in Roster.All.ToList())
                    if (!window.IsClosed) _ = window.Model.FollowMovesAsync(moves);
            },
            onTrashed: (trashed, entry) =>
            {
                foreach (var window in Roster.All.ToList())
                    if (!window.IsClosed)
                        foreach (var gone in trashed) _ = window.Model.FollowGoneAsync(gone);
            });
    }

    public override void Register(AppRegistry app)
    {
        app.Overlays.Add(new OverlayContribution("follow-moves.host", 5, window =>
        {
            Ensure(window.Services);
            Roster.Add(window);
            return null;
        }));
        app.TestStates.Add(new TestStateContribution("follow-moves", 60, window => new
        {
            followers = window.Services.FollowMoves.Ids,
            failures = window.Services.FollowMoves.Failures,
            windows = Roster.All.Count,
        }));
    }
}
