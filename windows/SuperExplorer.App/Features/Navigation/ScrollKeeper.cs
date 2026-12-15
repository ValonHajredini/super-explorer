using Microsoft.UI.Dispatching;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Navigation;

/// <summary>
/// One pane's scroll memory: the model asks it where the view is before the pane leaves a folder, and it puts the view back once
/// the rows of a folder Back / Forward returned to are in.
/// </summary>
public sealed class ScrollKeeper
{
    private readonly ScrollRestoration restoration = new();

    public ScrollKeeper(WindowContext window, PaneId pane, Func<IScrollStateful?> view, DispatcherQueue queue)
    {
        var model = window.Model;
        // while a restore is still waiting the view is not where the user left it: keep what is remembered
        model.SetScrollSaver(pane, () => restoration.IsPending ? null : view()?.SaveScrollState());
        model.PaneChanged += id =>
        {
            if (id != pane || model.State.Pane(pane) is not { } state) return;
            restoration.FolderChanged(state.Path, state.RememberedScroll, state.ViewMode);
            if (model.Entries(pane).State == LoadState.Loading) return;
            // after every other follower of the model (the view takes the new rows), and after their layout
            queue.TryEnqueue(DispatcherQueuePriority.Low, () =>
            {
                if (model.State.Pane(pane) is null) return; // the pane went (a smaller layout, a closed tab) before this turn came
                if (restoration.Settle(model.Entries(pane).State == LoadState.Loaded)?.State is { } scroll)
                    view()?.RestoreScrollState(scroll);
            });
        };
        restoration.FolderChanged(model.State.Pane(pane)!.Path, null, model.State.Pane(pane)!.ViewMode);
    }
}
