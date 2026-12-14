namespace SuperExplorer.Core;

/// <summary>One entry of the sidebar's quick-access list.</summary>
public sealed record FavoriteSpec(string Id, string Title, string Path)
{
    /// <summary>
    /// Home, Desktop, Documents, Downloads — the default list, Home first. <paramref name="home"/> is the folder treated as home
    /// (<c>SE_HOME</c> in tests). Windows lets a user move Desktop, Documents and Downloads (OneDrive does): hand their real places in
    /// and they are used; a null one is the folder of that name inside <paramref name="home"/>.
    /// </summary>
    public static IReadOnlyList<FavoriteSpec> Defaults(string home, string? desktop = null, string? documents = null, string? downloads = null)
    {
        var h = PathUtil.Normalize(home);
        string Place(string? known, string name) => known is { Length: > 0 } ? PathUtil.Normalize(known) : PathUtil.Combine(h, name);
        return
        [
            new FavoriteSpec("home", PathUtil.Name(h), h),
            new FavoriteSpec("desktop", "Desktop", Place(desktop, "Desktop")),
            new FavoriteSpec("documents", "Documents", Place(documents, "Documents")),
            new FavoriteSpec("downloads", "Downloads", Place(downloads, "Downloads")),
        ];
    }
}
