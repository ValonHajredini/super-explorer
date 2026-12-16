namespace SuperExplorer.Core;

/// <summary>One folder of the address bar; <see cref="Of"/> gives them from the root down.</summary>
public sealed record Crumb(string Path, string Label)
{
    public static IReadOnlyList<Crumb> Of(string folder)
    {
        var parts = PathUtil.Components(folder);
        var crumbs = new List<Crumb>(parts.Count);
        var path = "";
        for (var i = 0; i < parts.Count; i++)
        {
            path = i == 0 ? parts[0] : PathUtil.Combine(path, parts[i]);
            // "C:\" reads "C:"; a share keeps \\server\share
            crumbs.Add(new Crumb(path, i == 0 ? parts[0].TrimEnd('\\') : parts[i]));
        }
        return crumbs;
    }
}
