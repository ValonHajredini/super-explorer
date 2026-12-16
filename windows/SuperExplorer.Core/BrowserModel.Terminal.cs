namespace SuperExplorer.Core;

/// <summary>Terminal panes (<c>Terminal/TerminalPanes.cs</c>): the model places them, closes them and tells the views.</summary>
public sealed partial class BrowserModel
{
    /// <summary>
    /// The pane that shows files when <paramref name="id"/> is asked to: itself, unless it is a terminal; then the file pane beside
    /// it (made if the tab has none), which becomes active.
    /// </summary>
    public PaneId FilePane(PaneId id)
    {
        if (State.Pane(id) is not { ListsFolder: false } || State.TabContaining(id) is not { } tab) return id;
        var was = tab.ActivePaneId;
        if (tab.RevealFilePane(id) is not { } shown) return id;
        if (!shown.Change.IsEmpty) Placed(shown.Change);
        else if (was != shown.Id) ActivePaneChanged?.Invoke(shown.Id);
        return shown.Id;
    }

    /// <summary>"Open terminal here": a terminal already in <paramref name="folder"/> is activated, else one is placed. Null = no room.</summary>
    public PaneId? OpenTerminal(string folder, PaneId origin, bool newPane = false)
    {
        if (State.TabContaining(origin) is not { } tab) return null;
        if (!newPane && tab.TerminalIn(folder) is { } there)
        {
            ActivatePane(there);
            return there;
        }
        if (tab.PlaceTerminal(folder, origin, newPane) is not { } placed) return null;
        // a file pane that turned into a terminal lets go of its folder
        if (State.Pane(placed.Id) is { ListsFolder: false } && entries.Remove(placed.Id, out var gone)) gone.Dispose();
        scrollSavers.Remove(placed.Id);
        Placed(placed.Change);
        PaneChanged?.Invoke(placed.Id);
        return placed.Id;
    }

    /// <summary>The terminal's shell ended or its pane was closed: the pane goes; a lone terminal turns back into the list of its folder.</summary>
    public bool CloseTerminal(PaneId id)
    {
        if (State.Pane(id) is not { ListsFolder: false } pane || State.TabContaining(id) is not { } tab) return false;
        if (tab.Panes.Count > 1) return ClosePane(id);
        pane.ViewMode = PaneViewModes.List;
        PaneChanged?.Invoke(id);
        _ = Entries(id).UpdateAsync();
        return true;
    }

    /// <summary>The shell went to another folder: the terminal pane says so. A terminal keeps no history.</summary>
    public void SetTerminalFolder(PaneId id, string folder)
    {
        if (State.Pane(id) is not { ListsFolder: false } pane || PathUtil.Same(pane.Path, folder)) return;
        pane.Navigate(folder, replace: true);
        PaneChanged?.Invoke(id);
    }

    private void Placed(PaneChange change)
    {
        LayoutChanged?.Invoke();
        foreach (var added in change.Added) _ = Entries(added).UpdateAsync();
        ActivePaneChanged?.Invoke(State.ActiveTab.ActivePaneId);
    }
}
