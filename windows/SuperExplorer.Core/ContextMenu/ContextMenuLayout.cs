namespace SuperExplorer.Core;

/// <summary>
/// The blocks of the app's own part of the right-click menu, top to bottom (the Mac app's <c>ContextMenuGroup</c>, with the
/// blocks Windows needs). A feature puts its line in the block it belongs to; the Windows menu's own lines come after them all.
/// </summary>
public static class ContextMenuGroup
{
    /// <summary>Open, Open with, Open in new tab / window.</summary>
    public const int Open = 1;
    /// <summary>Background menu: View, Sort by, Refresh.</summary>
    public const int View = 5;
    /// <summary>Cut, Copy, Paste, Delete, Rename — only where the Windows menu does not bring its own.</summary>
    public const int Clipboard = 30;
    /// <summary>The app's extras: Add to Sidebar, New group, Add to Drop Stack, Set apps, Copy as path.</summary>
    public const int Extras = 40;
}

public sealed record ContextMenuSlot(string Id, int Group, int Order);

/// <summary>
/// The order and grouping of the app's lines: sorted by group, then order (ties keep registration order), a separator between two
/// groups, never one at the top or bottom.
/// </summary>
public static class ContextMenuLayout
{
    /// <summary><paramref name="items"/> in registration order → the ids top to bottom, null where a separator goes.</summary>
    public static IReadOnlyList<string?> Arrange(IEnumerable<ContextMenuSlot> items)
    {
        var slots = new List<string?>();
        int? last = null;
        // OrderBy is stable, so ties stay in the order registered
        foreach (var item in items.OrderBy(i => i.Group).ThenBy(i => i.Order))
        {
            if (last != null && last != item.Group) slots.Add(null);
            last = item.Group;
            slots.Add(item.Id);
        }
        return slots;
    }
}
