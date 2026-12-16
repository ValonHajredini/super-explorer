namespace SuperExplorer.Core;

/// <summary>
/// What the setup sheet edits before Save: the rules of "same as the parent", "custom", override and reset — pure, so they are
/// unit-tested and the sheet only shows them.
/// </summary>
public sealed record LauncherDraft(LauncherDraft.SourceKind Source, IReadOnlyList<LauncherItem> Items, bool Inherit = true)
{
    /// <summary><c>Inherit</c> = "Same as &lt;ancestor&gt;" (the folder has no set of its own); <c>Custom</c> = its own items.</summary>
    public enum SourceKind { Inherit, Custom }

    /// <summary>
    /// The sheet's starting point for <paramref name="folder"/>. A folder with its own set opens on "Custom" with that set; any other opens on
    /// "Same as &lt;ancestor&gt;", and the items it starts from if the user switches to "Custom" are a copy of what the ancestor (or the default)
    /// provides. <c>Inherited</c> is what the "Same as …" line names.
    /// </summary>
    public static (LauncherDraft Draft, LauncherResolved Inherited) Initial(
        string folder, IReadOnlyDictionary<string, LauncherSet> saved, IReadOnlyList<LauncherItem> defaultItems, string home)
    {
        var inherited = LauncherRules.Inherited(folder, saved, defaultItems, home);
        var key = LauncherKey.Normalize(folder);
        var own = saved.FirstOrDefault(s => PathUtil.Comparer.Equals(s.Key, key));
        if (own.Value is { } set)
            return (new LauncherDraft(SourceKind.Custom, set.Items.Select(i => i.Cloned()).ToList(), set.Inherit), inherited);
        return (new LauncherDraft(SourceKind.Inherit, inherited.Items.Select(i => i.Cloned()).ToList(), true), inherited);
    }

    /// <summary>The saved sets after Save: "Same as …" removes the folder's own set (the reset), "Custom" writes it.</summary>
    public IReadOnlyDictionary<string, LauncherSet> AppliedTo(IReadOnlyDictionary<string, LauncherSet> saved, string folder)
    {
        var map = new Dictionary<string, LauncherSet>(saved, PathUtil.Comparer);
        var key = LauncherKey.Normalize(folder);
        if (Source == SourceKind.Inherit) map.Remove(key);
        else map[key] = new LauncherSet(Items, Inherit);
        return map;
    }

    /// <summary>The first conditional item whose pattern is blank (it would never show), else null: Save refuses it.</summary>
    public LauncherItem? BlankPatternItem => Source == SourceKind.Custom ? Items.FirstOrDefault(i => i.ShowWhen.IsBlankPattern) : null;

    /// <summary>The first command that cannot be run (empty, too long, several lines), else null: Save refuses it.</summary>
    public (LauncherItem Item, LauncherCommand.Problem Problem)? BadCommand
    {
        get
        {
            if (Source != SourceKind.Custom) return null;
            foreach (var item in Items)
                if (item.Kind is LauncherCommandKind c && LauncherCommand.ProblemWith(c.Command) is { } problem) return (item, problem);
            return null;
        }
    }

    // MARK: editing the list

    /// <summary>The item <paramref name="id"/> moved to where <paramref name="target"/> is. The same list when nothing moves.</summary>
    public static IReadOnlyList<LauncherItem> Moved(IReadOnlyList<LauncherItem> items, string id, string target)
    {
        var from = IndexOf(items, id);
        var to = IndexOf(items, target);
        if (from < 0 || to < 0 || from == to) return items;
        var list = items.ToList();
        var item = list[from];
        list.RemoveAt(from);
        list.Insert(to, item);
        return list;
    }

    /// <summary>The item moved to <paramref name="slot"/> of the list as it is now (a drop BETWEEN rows: 0 = above the first, Count = below the last).</summary>
    public static IReadOnlyList<LauncherItem> MovedToSlot(IReadOnlyList<LauncherItem> items, string id, int slot)
    {
        var from = IndexOf(items, id);
        if (from < 0) return items;
        var list = items.ToList();
        var item = list[from];
        list.RemoveAt(from);
        var to = Math.Clamp(slot > from ? slot - 1 : slot, 0, list.Count);
        list.Insert(to, item);
        return list.Select(i => i.Id).SequenceEqual(items.Select(i => i.Id)) ? items : list;
    }

    /// <summary>The item one place up (-1) or down (+1); the same list at either end.</summary>
    public static IReadOnlyList<LauncherItem> MovedBy(IReadOnlyList<LauncherItem> items, string id, int delta)
    {
        var from = IndexOf(items, id);
        if (from < 0) return items;
        var to = from + delta;
        return to < 0 || to >= items.Count ? items : Moved(items, id, items[to].Id);
    }

    private static int IndexOf(IReadOnlyList<LauncherItem> items, string id)
    {
        for (var i = 0; i < items.Count; i++) if (items[i].Id == id) return i;
        return -1;
    }
}
