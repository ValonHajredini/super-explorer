namespace SuperExplorer.Core;

/// <summary>Terminal panes (<c>Terminal/TerminalPanes.cs</c>): the model places them, closes them and tells the views.</summary>
public sealed partial class BrowserModel
{
    /// <summary>
    /// The pane that shows files when <paramref name="id"/> is asked to: itself, unless it is a terminal or the Super Drop map; then
    /// the file pane beside it, which becomes active. A terminal with none gets one made to its left; a lone map becomes the list
    /// of its folder again.
    /// </summary>
    public PaneId FilePane(PaneId id)
    {
        if (State.Pane(id) is not { ListsFolder: false } asked || State.TabContaining(id) is not { } tab) return id;
        var was = tab.ActivePaneId;
        var wasMap = asked.IsSuperDrop;
        if (tab.RevealFilePane(id) is not { } shown) return id;
        if (wasMap && asked.ListsFolder)
        {
            // it turned into a list in place: the host builds the folder's view, the listing starts
            PaneChanged?.Invoke(id);
            _ = Entries(id).UpdateAsync();
        }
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
        if (State.Pane(placed.Id) is { IsTerminal: true } && entries.Remove(placed.Id, out var gone)) gone.Dispose();
        scrollSavers.Remove(placed.Id);
        Placed(placed.Change);
        PaneChanged?.Invoke(placed.Id);
        return placed.Id;
    }

    /// <summary>The terminal's shell ended or its pane was closed: the pane goes; a lone terminal turns back into the list of its folder.</summary>
    public bool CloseTerminal(PaneId id)
    {
        if (State.Pane(id) is not { IsTerminal: true } pane || State.TabContaining(id) is not { } tab) return false;
        if (tab.Panes.Count > 1) return ClosePane(id);
        pane.ViewMode = PaneViewModes.List;
        PaneChanged?.Invoke(id);
        _ = Entries(id).UpdateAsync();
        return true;
    }

    /// <summary>The shell went to another folder: the terminal pane says so. A terminal keeps no history.</summary>
    public void SetTerminalFolder(PaneId id, string folder)
    {
        if (State.Pane(id) is not { IsTerminal: true } pane || PathUtil.Same(pane.Path, folder)) return;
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
