namespace SuperExplorer.Core;

/// <summary>Split panes: the layout of the tab, which pane is active, where the dividers are. The rules are <c>SplitLayout.cs</c>.</summary>
public sealed partial class BrowserModel
{
    /// <summary>Another pane (or tab) became the active one: what the window's chrome shows follows it.</summary>
    public event Action<PaneId>? ActivePaneChanged;
    /// <summary>The tab's layout changed: panes came or went, or a divider moved.</summary>
    public event Action? LayoutChanged;

    public TabState ActiveTab => State.ActiveTab;
    public TabLayout Layout => State.ActiveTab.Layout;

    /// <summary>Makes a pane the active one; false when it already was (or is unknown).</summary>
    public bool ActivatePane(PaneId id)
    {
        if (!State.ActivatePane(id)) return false;
        ActivePaneChanged?.Invoke(id);
        return true;
    }

    /// <summary>Switches the layout. A new pane lists its folder; a pane that went lets go of its listing.</summary>
    public async Task SetLayoutAsync(TabLayout layout)
    {
        var change = State.SetLayout(layout);
        if (change.IsEmpty && State.ActiveTab.Layout == layout)
        {
            LayoutChanged?.Invoke();
            return;
        }
        Forget(change.Removed);
        LayoutChanged?.Invoke();
        await Task.WhenAll(change.Added.Select(id => Entries(id).UpdateAsync()).ToList());
    }

    /// <summary>Closes a pane (never the last one); the one before it takes over when it was active.</summary>
    public bool ClosePane(PaneId id)
    {
        var wasActive = State.ActiveTab.ActivePaneId == id;
        if (State.ClosePane(id) is not { } change) return false;
        Forget(change.Removed);
        LayoutChanged?.Invoke();
        if (wasActive) ActivePaneChanged?.Invoke(State.ActiveTab.ActivePaneId);
        return true;
    }

    public void SetSplitSizes(SplitSizes sizes)
    {
        if (State.ActiveTab.Split == sizes) return;
        State.SetSplitSizes(sizes);
        LayoutChanged?.Invoke();
    }

    private void Forget(IEnumerable<PaneId> removed)
    {
        foreach (var id in removed)
        {
            if (entries.Remove(id, out var gone)) gone.Dispose();
            scrollSavers.Remove(id);
        }
    }
}
