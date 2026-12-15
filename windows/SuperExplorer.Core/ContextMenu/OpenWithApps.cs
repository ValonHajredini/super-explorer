namespace SuperExplorer.Core;

/// <summary>One application "Open with" offers. <see cref="Id"/> is what Windows calls its handler (a path, or a Store app's id).</summary>
public sealed record OpenWithApp(string Id, string Name, bool IsDefault = false, bool IsRecommended = false);

/// <summary>
/// The pure side of "Open with" (the Mac's <c>OpenWithApps</c>): Windows' handlers into a tidy list with the default first, and the
/// list for several files. Nothing here asks the system.
/// </summary>
public static class OpenWithApps
{
    /// <summary>A menu longer than this is a wall, not a menu.</summary>
    public const int MaxApps = 30;
    /// <summary>A selection of more kinds than this offers no app at all: one that opens the kinds looked up might not open the rest.</summary>
    public const int MaxTypes = 25;

    /// <summary>One entry per name; the default first, then the rest by name.</summary>
    public static IReadOnlyList<OpenWithApp> Tidy(IEnumerable<OpenWithApp> handlers, IComparer<string>? names = null)
    {
        var byName = new Dictionary<string, OpenWithApp>(StringComparer.CurrentCultureIgnoreCase);
        foreach (var app in handlers)
        {
            var name = app.Name.Trim();
            if (name.Length == 0 || app.Id.Length == 0) continue;
            if (!byName.TryGetValue(name, out var kept) || (app.IsDefault && !kept.IsDefault)) byName[name] = app with { Name = name };
        }
        return byName.Values.OrderByDescending(a => a.IsDefault)
            .ThenBy(a => a.Name, names ?? StringComparer.CurrentCultureIgnoreCase).Take(MaxApps).ToList();
    }

    /// <summary>The apps that can open EVERY file (one list per kind of file). The default is kept only when they all share it.</summary>
    public static IReadOnlyList<OpenWithApp> Combine(IReadOnlyList<IReadOnlyList<OpenWithApp>> lists, IComparer<string>? names = null)
    {
        if (lists.Count == 0) return [];
        var common = lists[0].AsEnumerable();
        foreach (var list in lists.Skip(1))
        {
            var here = list.ToDictionary(a => a.Name, StringComparer.CurrentCultureIgnoreCase);
            common = common.Where(a => here.ContainsKey(a.Name))
                .Select(a => a with { IsDefault = a.IsDefault && here[a.Name].IsDefault });
        }
        return Tidy(common.ToList(), names);
    }
}
