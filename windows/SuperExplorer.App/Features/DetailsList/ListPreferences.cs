using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>
/// The per-folder sort and columns (one store for the whole app), and the two things a user's choice does: change what the pane
/// shows and remember it for the folder. The header and the menu both come through here.
/// </summary>
public static class ListPreferences
{
    private static ListViewSettingsFile? file;

    /// <summary>"Size the columns to fit": only the view that shows the pane can measure its names. Column null = all.</summary>
    public static event Action<PaneId, ListColumnId?>? FitRequested;

    public static ListViewSettingsFile File(WindowContext window)
    {
        if (file != null) return file;
        var made = file = new ListViewSettingsFile(window.Services.Environment.UserData);
        // the sort and columns a folder was left with follow it when it is renamed or moved
        window.Services.FollowMoves.Register("list-view", onMoves: (moves, _) =>
        {
            if (!made.Settings.Rebase(moves)) return;
            made.Save();
        });
        return made;
    }

    public static ListColumnLayout Columns(WindowContext window, PaneId pane) =>
        File(window).Settings.ColumnsFor(window.Model.State.Pane(pane)!.Path);

    public static void SetColumns(WindowContext window, PaneId pane, ListColumnLayout columns)
    {
        if (columns.Equals(Columns(window, pane))) return;
        var store = File(window);
        store.Settings.Remember(columns, window.Model.State.Pane(pane)!.Path);
        store.Save();
        window.Model.Announce(pane);
    }

    public static Task SortAsync(WindowContext window, PaneId pane, SortSpec sort)
    {
        var store = File(window);
        store.Settings.Remember(sort, window.Model.State.Pane(pane)!.Path);
        store.Save();
        window.Model.State.SetSort(pane, sort);
        window.Model.Announce(pane); // the header's arrow and the menu's marks do not wait for the rows
        return window.Model.Entries(pane).UpdateAsync();
    }

    /// <summary>A header click: the same column reverses, another one starts in Explorer's direction.</summary>
    public static Task SortByAsync(WindowContext window, PaneId pane, SortKey key)
    {
        var sort = window.Model.State.Pane(pane)!.Sort;
        return SortAsync(window, pane, sort.Key == key ? sort with { Ascending = !sort.Ascending } : SortSpec.FirstClick(key));
    }

    /// <summary>A pane arrived in a folder: give it that folder's sort (else the last one used).</summary>
    public static void Arrive(WindowContext window, PaneId pane)
    {
        var state = window.Model.State.Pane(pane)!;
        var sort = File(window).Settings.SortFor(state.Path);
        if (state.Sort == sort) return;
        window.Model.State.SetSort(pane, sort);
        // a folder that is still being listed is sorted by it when it is in; only rows that are already here are sorted again
        var entries = window.Model.Entries(pane);
        if (entries.State == LoadState.Loaded) _ = entries.UpdateAsync();
    }

    public static void Fit(PaneId pane, ListColumnId? column) => FitRequested?.Invoke(pane, column);
}
