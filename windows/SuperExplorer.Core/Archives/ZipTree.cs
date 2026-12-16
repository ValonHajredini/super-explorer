namespace SuperExplorer.Core;

/// <summary>One row of the archive's contents.</summary>
public sealed class ZipTreeNode(string name, string path, bool isFolder)
{
    public string Name { get; } = name;
    /// <summary>The name inside the archive, "/"-separated, no trailing slash.</summary>
    public string Path { get; } = path;
    public bool IsFolder { get; internal set; } = isFolder;
    /// <summary>A file's size (what it is once extracted); null for a folder.</summary>
    public ulong? Size { get; internal set; }
    public List<ZipTreeNode> Children { get; } = [];
    internal Dictionary<string, ZipTreeNode>? Index;
}

/// <summary>
/// The contents of a ZIP as a tree (w_34, the Mac's <c>ZipTree</c>), built from the table of contents alone — nothing is extracted to
/// look. <c>__MACOSX/</c> and <c>._</c> companions are neither shown nor counted; at most <see cref="EntryCap"/> entries become rows
/// ("and N more" says the rest); a folder only implied by a path is a row too; folders sort first, then by name the way the list does;
/// a path deeper than <see cref="DepthLimit"/> levels ends in one row (the tree is walked by recursion).
/// </summary>
public sealed class ZipTree
{
    public const int EntryCap = 10_000, DepthLimit = 32;

    public IReadOnlyList<ZipTreeNode> Roots { get; private init; } = [];
    /// <summary>Rows in the tree (folders included).</summary>
    public int ItemCount { get; private init; }
    public int Files { get; private init; }
    public int Folders { get; private init; }
    /// <summary>The entries past the cap: "and N more".</summary>
    public int More { get; private init; }
    /// <summary>The sum of the files' sizes, saturating (a ZIP64 size can claim anything); null when the list was cut — no totals for a part.</summary>
    public ulong? TotalSize { get; private init; }
    public bool IsCut => More > 0;

    public static ZipTree Build(IReadOnlyList<ZipEntry> entries, int cap = EntryCap)
    {
        var top = new ZipTreeNode("", "", true) { Index = new(StringComparer.OrdinalIgnoreCase) };
        int taken = 0, more = 0, rows = 0, files = 0, folders = 0;
        ulong total = 0;
        foreach (var entry in entries)
        {
            if (entry.IsMacMetadata) continue;
            var parts = entry.Name.Replace('\\', '/').Split('/', StringSplitOptions.RemoveEmptyEntries).Where(p => p != ".").ToList();
            if (parts.Count == 0) continue;
            if (taken >= cap) { more++; continue; }
            taken++;
            if (parts.Count > DepthLimit) parts = [.. parts.Take(DepthLimit - 1), string.Join('/', parts.Skip(DepthLimit - 1))];
            var node = top;
            for (var i = 0; i < parts.Count; i++)
            {
                var last = i == parts.Count - 1;
                node.Index ??= new(StringComparer.OrdinalIgnoreCase);
                if (!node.Index.TryGetValue(parts[i], out var child))
                {
                    child = new ZipTreeNode(parts[i], node.Path.Length == 0 ? parts[i] : node.Path + "/" + parts[i], isFolder: !last || entry.IsDirectory);
                    node.Index[parts[i]] = child;
                    node.Children.Add(child);
                    rows++;
                    if (child.IsFolder) folders++; else files++;
                }
                node = child;
                if (!last && !node.IsFolder) { node.IsFolder = true; files--; folders++; } // a file name used as a folder: it is one
            }
            if (!node.IsFolder)
            {
                node.Size = entry.Size;
                total = total > ulong.MaxValue - entry.Size ? ulong.MaxValue : total + entry.Size;
            }
        }
        Sort(top);
        return new ZipTree { Roots = top.Children, ItemCount = rows, Files = files, Folders = folders, More = more, TotalSize = more > 0 ? null : total };
    }

    private static void Sort(ZipTreeNode node)
    {
        node.Index = null;
        if (node.Children.Count > 1)
            node.Children.Sort((a, b) => a.IsFolder != b.IsFolder ? (a.IsFolder ? -1 : 1) : NaturalNameComparer.Instance.Compare(a.Name, b.Name));
        foreach (var child in node.Children) if (child.IsFolder) Sort(child);
    }

    /// <summary>The rows in the order they are drawn when everything is open (for tests and the state).</summary>
    public IEnumerable<ZipTreeNode> Flatten()
    {
        var stack = new Stack<ZipTreeNode>(Roots.Reverse());
        while (stack.Count > 0)
        {
            var node = stack.Pop();
            yield return node;
            for (var i = node.Children.Count - 1; i >= 0; i--) stack.Push(node.Children[i]);
        }
    }
}

/// <summary>The words of the archive preview.</summary>
public static class ZipPreviewText
{
    public const string Reading = "Reading the archive…";
    public const string Note = "Inside the archive (not extracted)";

    /// <summary>One plain sentence for a file that is not a ZIP or is damaged (the same words the extraction uses, shorter).</summary>
    public static string Message(ZipException error) => error.Kind switch
    {
        ZipErrorKind.NotAZip or ZipErrorKind.Damaged => "This archive can’t be shown. It may be damaged or not a ZIP.",
        ZipErrorKind.TooManyEntries => "This archive holds too many items to list.",
        ZipErrorKind.MultiPart => "This archive is split into several files, which can’t be shown.",
        _ => "This archive can’t be shown.",
    };

    /// <summary>"12 items", "1 item"; "and 5 more" once cut.</summary>
    public static string Count(ZipTree tree) =>
        Formatting.ItemCount(tree.ItemCount) + (tree.More > 0 ? $" · and {tree.More:N0} more" : "");

    /// <summary>"3 files, 2 folders · 1.2 MB" (no size once the list was cut).</summary>
    public static string Totals(ZipTree tree)
    {
        var files = tree.Files == 1 ? "1 file" : $"{tree.Files:N0} files";
        var folders = tree.Folders == 1 ? "1 folder" : $"{tree.Folders:N0} folders";
        var line = tree.Folders == 0 ? files : $"{files}, {folders}";
        return tree.TotalSize is { } size ? $"{line} · {Formatting.FormatSize((long)Math.Min(size, long.MaxValue))}" : line;
    }
}
