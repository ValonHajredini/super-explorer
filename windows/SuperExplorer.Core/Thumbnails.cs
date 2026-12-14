namespace SuperExplorer.Core;

/// <summary>How big a thumbnail is asked for (the Mac's <c>ThumbnailSizing</c>).</summary>
public static class ThumbnailSizing
{
    /// <summary>
    /// Thumbnails are made for these sizes only, never for every value the icon-size slider passes through: dragging it re-uses what
    /// is cached and asks Windows for at most one new size.
    /// </summary>
    public static readonly IReadOnlyList<int> Buckets = [32, 48, 64, 96, 128, 160, 192, 256];

    /// <summary>The smallest bucket that is at least <paramref name="size"/> (the largest for anything bigger).</summary>
    public static int Bucket(double size) => Buckets.FirstOrDefault(b => b >= size, Buckets[^1]);
}

/// <summary>Which entries are worth asking about.</summary>
public static class ThumbnailPolicy
{
    /// <summary>Files only: a folder, a link or an empty file has no content to draw.</summary>
    public static bool WantsThumbnail(FileEntry entry) => !entry.IsDirectory && !entry.IsLink && entry.Size != 0;
}

/// <summary>One cached picture: the file as it is now (path, modification time, size) at one pixel size.</summary>
public readonly record struct ThumbnailKey(string Path, long Modified, long Size, int Pixels)
{
    public static ThumbnailKey For(FileEntry entry, int pixels) =>
        new(entry.Path, entry.Modified?.Ticks ?? 0, entry.Size ?? -1, pixels);
}

/// <summary>
/// A cache bounded by the bytes its values take: the least recently used go first. An answer "there is no picture" is kept too
/// (at a small cost), so it is not asked again. Thread-safe.
/// </summary>
public sealed class ByteLimitedCache<TKey, TValue>(long limit) where TKey : notnull
{
    private readonly object gate = new();
    private readonly LinkedList<(TKey Key, TValue Value, long Cost)> order = new(); // most recent first
    private readonly Dictionary<TKey, LinkedListNode<(TKey Key, TValue Value, long Cost)>> map = [];
    private long bytes;

    public long Bytes { get { lock (gate) return bytes; } }
    public int Count { get { lock (gate) return map.Count; } }

    public bool TryGet(TKey key, out TValue value)
    {
        lock (gate)
        {
            if (!map.TryGetValue(key, out var node))
            {
                value = default!;
                return false;
            }
            order.Remove(node);
            order.AddFirst(node);
            value = node.Value.Value;
            return true;
        }
    }

    public void Set(TKey key, TValue value, long cost)
    {
        lock (gate)
        {
            if (map.Remove(key, out var old))
            {
                order.Remove(old);
                bytes -= old.Value.Cost;
            }
            if (cost > limit) return;
            map[key] = order.AddFirst((key, value, cost));
            bytes += cost;
            while (bytes > limit && order.Last is { } last)
            {
                order.RemoveLast();
                map.Remove(last.Value.Key);
                bytes -= last.Value.Cost;
            }
        }
    }
}
