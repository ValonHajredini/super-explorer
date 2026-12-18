namespace SuperExplorer.Core;

// The pure rules of the picture and video viewer (the Mac's X17): which files it shows, the list it steps through, the index on show,
// "3 of 12", what happens when the folder changes under it. No window and no Windows type: the viewer in Features/MediaViewer only
// draws what this decides.

/// <summary>What the viewer shows a file as.</summary>
public enum ViewerKind { Picture, Video }

public static class ViewerKinds
{
    /// <summary>Null = the viewer does not show it. A picture is anything the preview pane draws as one; a video is P6's video list (.ts stays text).</summary>
    public static ViewerKind? Kind(string? extension, long? size = null)
    {
        var ext = (extension ?? "").TrimStart('.');
        if (ext.Length == 0) return null;
        if (PreviewKinds.IsImage(ext)) return ViewerKind.Picture;
        return PreviewMediaKinds.Kind(ext, size) == PreviewMediaKind.Video ? ViewerKind.Video : null;
    }

    public static bool IsViewable(FileEntry entry) => !entry.IsDirectory && !entry.IsLink && Kind(entry.Extension, entry.Size) != null;
}

/// <summary>The list the viewer steps through and the item on show. Immutable: every change answers a new sequence.</summary>
public sealed record MediaSequence(IReadOnlyList<string> Paths, int Index)
{
    public static readonly MediaSequence Empty = new([], 0);

    public int Count => Paths.Count;
    public bool IsEmpty => Paths.Count == 0;
    public string? Current => IsEmpty ? null : Paths[Index];
    public bool CanStepBack => Index > 0;
    public bool CanStepForward => Index < Paths.Count - 1;

    /// <summary>"3 of 12" (the window's subtitle); empty for an empty list.</summary>
    public string Position => IsEmpty ? "" : $"{Index + 1} of {Paths.Count}";

    /// <summary>
    /// What opening <paramref name="opened"/> shows. One viewable item opened = every viewable item of the folder in the order shown;
    /// several opened = exactly those, in the order the folder shows them; <paramref name="fixedSet"/> (search or tag results) = the
    /// opened ones only, as given.
    /// </summary>
    public static MediaSequence For(IReadOnlyList<FileEntry> shown, IReadOnlyList<FileEntry> opened, bool fixedSet = false)
    {
        var openedViewable = opened.Where(ViewerKinds.IsViewable).ToList();
        if (openedViewable.Count == 0) return Empty;
        List<string> list;
        if (fixedSet || openedViewable.Count > 1)
        {
            var wanted = openedViewable.Select(e => e.Path).ToHashSet(PathUtil.Comparer);
            list = fixedSet
                ? openedViewable.Select(e => e.Path).ToList()
                : shown.Where(e => wanted.Contains(e.Path)).Select(e => e.Path).ToList();
            if (list.Count == 0) list = openedViewable.Select(e => e.Path).ToList();
        }
        else list = shown.Where(ViewerKinds.IsViewable).Select(e => e.Path).ToList();
        var first = openedViewable[0].Path;
        var at = list.FindIndex(p => PathUtil.Same(p, first));
        if (at < 0) { list.Insert(0, first); at = 0; }
        return new MediaSequence(list, at);
    }

    /// <summary>One step, no wrap: at either end it stays.</summary>
    public MediaSequence Step(int by) => GoTo(Index + by);

    public MediaSequence First() => GoTo(0);
    public MediaSequence Last() => GoTo(Paths.Count - 1);

    public MediaSequence GoTo(int index) => IsEmpty ? this : this with { Index = Math.Clamp(index, 0, Paths.Count - 1) };

    /// <summary>Which indexes are worth decoding ahead: the neighbours, the one in the direction of travel first.</summary>
    public IReadOnlyList<int> Neighbours(int direction)
    {
        var order = direction >= 0 ? new[] { Index + 1, Index - 1 } : new[] { Index - 1, Index + 1 };
        return order.Where(i => i >= 0 && i < Paths.Count).ToList();
    }

    /// <summary>
    /// The folder changed: <paramref name="viewable"/> is what it holds now, in the order shown. Items that are gone leave, new ones join in
    /// that order; the item on show stays on show, and if it is gone the one that took its place (the next, else the previous) is shown.
    /// Nothing left = <see cref="Empty"/>. A fixed set only loses what is gone.
    /// </summary>
    public MediaSequence Follow(IReadOnlyList<string> viewable, bool fixedSet = false)
    {
        var now = viewable.ToHashSet(PathUtil.Comparer);
        List<string> list;
        if (fixedSet) list = Paths.Where(now.Contains).ToList();
        else list = viewable.ToList();
        if (list.Count == 0) return Empty;
        if (Current is { } current)
        {
            var kept = list.FindIndex(p => PathUtil.Same(p, current));
            if (kept >= 0) return new MediaSequence(list, kept);
            // the one on show is gone: the first item after it that survives, else the last before it
            for (var i = Index + 1; i < Paths.Count; i++)
            {
                var at = list.FindIndex(p => PathUtil.Same(p, Paths[i]));
                if (at >= 0) return new MediaSequence(list, at);
            }
            for (var i = Index - 1; i >= 0; i--)
            {
                var at = list.FindIndex(p => PathUtil.Same(p, Paths[i]));
                if (at >= 0) return new MediaSequence(list, at);
            }
        }
        return new MediaSequence(list, Math.Min(Index, list.Count - 1));
    }

    /// <summary>The file was renamed or moved by the app: the same item, a new path.</summary>
    public MediaSequence Renamed(string from, string to) =>
        this with { Paths = Paths.Select(p => PathUtil.Same(p, from) ? to : p).ToList() };

    /// <summary>The scroll offset that puts tile <paramref name="index"/> in the middle of a strip <paramref name="viewport"/> wide (never below 0).</summary>
    public static double CenterOffset(int index, double tileWidth, double spacing, double viewport) =>
        Math.Max(0, index * (tileWidth + spacing) + tileWidth / 2 - viewport / 2);
}
