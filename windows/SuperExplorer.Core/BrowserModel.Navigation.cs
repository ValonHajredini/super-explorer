namespace SuperExplorer.Core;

/// <summary>Back, Forward, Up and the history menus: the pane's rules (<see cref="PaneState"/>), then the listing follows.</summary>
public sealed partial class BrowserModel
{
    private readonly Dictionary<PaneId, Func<ScrollState?>> scrollSavers = [];

    /// <summary>Who says where a pane's view is scrolled to. Asked just before the pane leaves a folder; null = keep what is known.</summary>
    public void SetScrollSaver(PaneId id, Func<ScrollState?> saver) => scrollSavers[id] = saver;

    private void RememberScroll(PaneId id)
    {
        // while a folder is still loading there are no rows to be scrolled: what was remembered before stays
        if (State.Pane(id)?.HasOverlay != true && scrollSavers.TryGetValue(id, out var saver) && Entries(id).State == LoadState.Loaded && saver() is { } scroll)
            State.Pane(id)?.RecordScroll(scroll);
    }

    public Task GoBackAsync(PaneId id) => WalkAsync(id, pane => pane.GoBack());
    public Task GoForwardAsync(PaneId id) => WalkAsync(id, pane => pane.GoForward());
    public Task GoUpAsync(PaneId id) => WalkAsync(id, pane => pane.GoUp());
    /// <summary>A pick from a Back / Forward menu: straight to that entry of the history.</summary>
    public Task GoToHistoryAsync(PaneId id, int index) => WalkAsync(id, pane => pane.Go(index));

    private Task WalkAsync(PaneId id, Func<PaneState, bool> move)
    {
        id = FilePane(id);
        if (State.Pane(id) is not { ListsFolder: true } pane) return Task.CompletedTask;
        RememberScroll(id);
        var from = pane.Path;
        if (!move(pane)) return Task.CompletedTask;
        if (!PathUtil.Same(from, pane.Path)) return Entries(id).UpdateAsync();
        // a history entry of the folder already shown: the rows may well stay as they are, so the views are told here
        SelectionChanged?.Invoke(id);
        PaneChanged?.Invoke(id);
        return Entries(id).ReloadAsync();
    }

    /// <summary>
    /// Opens <paramref name="folder"/> with <paramref name="file"/> selected (a typed file path). In the folder the pane is already in
    /// there is nothing new to list, so the listing is read again: that is what makes the view show the selection.
    /// </summary>
    public Task RevealAsync(PaneId id, string folder, string file)
    {
        id = FilePane(id);
        if (State.Pane(id) is not { } pane) return Task.CompletedTask;
        if (!PathUtil.Same(pane.Path, folder)) return NavigateAsync(id, folder, [file]);
        SetSelection(id, [file]);
        return ReloadAsync(id);
    }
}
