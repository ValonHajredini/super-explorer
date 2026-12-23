using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>Why a list is refused as a whole (§9.10): the receiver closes the line and answers <c>error protocol</c>; nothing is written.</summary>
public enum SuperDropPathRefusal
{
    Empty, Absolute, EmptyComponent, Dot, Control, PathTooLong, TooDeep, ParentMissing, ParentIsFile, Duplicate, TooManyEntries, TooMuchPath,
    SizeTooBig, OutOfOrder, NotAsOffered, NotComplete,
    /// <summary>A link at the top, a target that is not well formed or leaves its item, a loop, or a link whose name another entry has (§12.3).</summary>
    BadLink,
    /// <summary>More Mac data than a transfer may carry, or a true name that does not belong to its path (§12.4, §12.6).</summary>
    BadMacData,
}

/// <summary>The paths of a Super Drop list are hostile text (§9.10): this is the one place that judges them. Pure, no file system.</summary>
public static class SuperDropPaths
{
    public const int MaxEntries = 1_000_000;
    public const int MaxPathBytes = 1024;
    public const int MaxDepth = 128;
    public const int MaxTotalPathBytes = 64 * 1024 * 1024;

    /// <summary>The components of a raw path, or why it is refused: the hostile things only. The first component is the top-level one.</summary>
    public static (IReadOnlyList<string>? Components, SuperDropPathRefusal? Refusal) Components(string raw)
    {
        if (raw.Length == 0) return (null, SuperDropPathRefusal.Empty);
        int bytes;
        try { bytes = SuperDropMacRules.Strict.GetByteCount(raw); } catch (EncoderFallbackException) { return (null, SuperDropPathRefusal.Control); }
        if (bytes > MaxPathBytes) return (null, SuperDropPathRefusal.PathTooLong);
        if (raw[0] == '/') return (null, SuperDropPathRefusal.Absolute);
        foreach (var rune in raw.EnumerateRunes())
            if (rune.Value < 0x20 || (rune.Value >= 0x7F && rune.Value <= 0x9F)) return (null, SuperDropPathRefusal.Control);
        var pieces = raw.Split('/');
        if (pieces.Length > MaxDepth) return (null, SuperDropPathRefusal.TooDeep);
        foreach (var piece in pieces)
        {
            if (piece.Length == 0) return (null, SuperDropPathRefusal.EmptyComponent);
            if (piece is "." or "..") return (null, SuperDropPathRefusal.Dot);
        }
        return (pieces, null);
    }

    /// <summary>The key of a whole cleaned path (the components' keys joined by '/').</summary>
    public static string CollisionKey(IEnumerable<string> components) => string.Join('/', components.Select(SuperDropNameKey.Of));
}

/// <summary>The one rule that decides whether a symbolic link may travel and be made (§12.3). Pure: nothing on disk is looked at.</summary>
public static class SuperDropLinkRules
{
    public const int MaxTargetBytes = 1024;
    public const int MaxHops = 16;
    private const int MaxSteps = 20_000;

    /// <summary>The target text alone: not empty, at most 1,024 bytes, not absolute, no control character, no empty component.</summary>
    public static bool IsWellFormed(string target)
    {
        if (target.Length == 0 || target[0] == '/') return false;
        try { if (SuperDropMacRules.Strict.GetByteCount(target) > MaxTargetBytes) return false; } catch (EncoderFallbackException) { return false; }
        foreach (var c in target) if (c < 0x20 || (c >= 0x7F && c <= 0x9F)) return false;
        foreach (var piece in target.Split('/')) if (piece.Length == 0) return false;
        return true;
    }

    public static string Key(IEnumerable<string> components) => SuperDropPaths.CollisionKey(components);

    /// <summary>Is the link at <paramref name="path"/> (components, the first the top-level item) with <paramref name="target"/> safe, given every link of the transfer (key of a link's path to its target)?</summary>
    public static bool IsSafe(IReadOnlyList<string> path, string target, IReadOnlyDictionary<string, string> links)
    {
        if (path.Count < 2) return false;
        var hops = 0;
        var steps = 0;
        var stack = path.Take(path.Count - 1).Select(SuperDropNameKey.Of).ToList();

        bool Walk(string text)
        {
            if (!IsWellFormed(text)) return false;
            foreach (var piece in text.Split('/'))
            {
                steps++;
                if (steps > MaxSteps) return false;
                if (piece == ".") continue;
                if (piece == "..")
                {
                    if (stack.Count <= 1) return false;
                    stack.RemoveAt(stack.Count - 1);
                    continue;
                }
                stack.Add(SuperDropNameKey.Of(piece));
                if (links.TryGetValue(string.Join('/', stack), out var inner))
                {
                    hops++;
                    if (hops > MaxHops) return false;
                    stack.RemoveAt(stack.Count - 1);
                    if (!Walk(inner)) return false;
                }
            }
            return true;
        }
        return Walk(target);
    }
}

/// <summary>What the offer says about a transfer, as the list is checked against it (§9.3).</summary>
public static class SuperDropOffer
{
    public const long MaxSize = SuperDropMessage.Offer.MaxSize;
    public const int MaxItems = SuperDropMessage.Offer.MaxItems;
}

/// <summary>
/// The list as the receiver builds it, part by part (§9.3 and §9.10). Every entry is checked as it arrives; the first hostile one refuses the whole transfer.
/// A name that is only unlucky is never refused: it becomes what the receiving system can hold (<see cref="SuperDropNameRules"/>) and is counted as changed.
/// </summary>
public sealed class SuperDropList
{
    public const int MaxReported = 100;

    private sealed class Row
    {
        public required string Path;
        public required IReadOnlyList<string> Components;
        public required SuperDropEntry Source;
        public string? DiskPath;
        public bool Changed;
    }

    private readonly SuperDropMessage.Offer _offer;
    private readonly int _budget, _hardLimit;
    private readonly List<Row> _rows = [];
    private int _nextPart;
    private long _pathBytes;
    private readonly Dictionary<string, int> _rawIndex = new(StringComparer.Ordinal);
    private readonly HashSet<string> _taken = new(StringComparer.Ordinal);
    private readonly Dictionary<string, int> _lastNumber = new(StringComparer.Ordinal);
    private readonly List<SuperDropOfferItem> _firstTop = [];
    private readonly Dictionary<string, string> _linkTable = new(StringComparer.Ordinal);
    private readonly List<(IReadOnlyList<string> Components, string Target)> _linkChecks = [];
    private readonly HashSet<string> _linkKeys = new(StringComparer.Ordinal);
    private readonly List<SuperDropNameChange> _changes = [];

    public SuperDropList(SuperDropMessage.Offer offer, SuperDropNameRules? rules = null, int destinationLength = 0)
    {
        _offer = offer;
        Rules = rules ?? SuperDropNameRules.Windows;
        _budget = Rules.PathBudget(destinationLength);
        _hardLimit = SuperDropNameRules.MaxPath(Rules.Platform) - destinationLength - 1;
    }

    public SuperDropNameRules Rules { get; }
    public bool IsComplete { get; private set; }
    public int FileCount { get; private set; }
    public int FolderCount { get; private set; }
    public long TotalSize { get; private set; }
    public int TopCount { get; private set; }
    public int ChangedCount { get; private set; }
    public IReadOnlyList<SuperDropNameChange> Changes => _changes;
    public long LargestFile { get; private set; }
    public int LinkCount { get; private set; }
    public long BigTotal { get; private set; }
    public long InlineTotal { get; private set; }
    public int Count => _rows.Count;

    /// <summary>The accepted entries so far, each with the path it is written under on this system.</summary>
    public IReadOnlyList<SuperDropPlannedEntry> Entries =>
        _rows.Select((r, i) => new SuperDropPlannedEntry(i, r.Source, r.Path) { DiskPath = r.DiskPath, Changed = r.Changed }).ToList();

    public SuperDropPlannedEntry Planned(int index)
    {
        var r = _rows[index];
        return new SuperDropPlannedEntry(index, r.Source, r.Path) { DiskPath = r.DiskPath, Changed = r.Changed };
    }

    /// <summary>The list indexes of the file entries, in order (what <c>file</c> messages name).</summary>
    public IReadOnlyList<int> FileIndexes => Enumerable.Range(0, _rows.Count).Where(i => _rows[i].Source.Kind == SuperDropEntryKind.File).ToList();

    /// <summary>The entry at <paramref name="index"/> as the sender wrote it (its size as the list holds it now).</summary>
    public SuperDropEntry Source(int index) => _rows[index].Source;

    /// <summary>The size of the file at <paramref name="index"/> as the list holds it now.</summary>
    public long SizeOf(int index) => _rows[index].Source.Size;

    /// <summary>A file whose size changed while the line was down (§13.6): its own bytes are <paramref name="size"/> now.</summary>
    public void ChangeSize(int index, long size)
    {
        if (index < 0 || index >= _rows.Count || _rows[index].Source.Kind != SuperDropEntryKind.File || size < 0) return;
        var row = _rows[index];
        TotalSize += size - row.Source.Size;
        row.Source = row.Source with { Size = size };
        LargestFile = Math.Max(LargestFile, size);
    }

    /// <summary>Add part <paramref name="part"/>. Null = good; a refusal closes the line.</summary>
    public SuperDropPathRefusal? Add(int part, IReadOnlyList<SuperDropEntry> incoming, bool last)
    {
        if (IsComplete || part != _nextPart) return SuperDropPathRefusal.OutOfOrder;
        _nextPart++;
        foreach (var entry in incoming)
        {
            if (_rows.Count >= SuperDropPaths.MaxEntries) return SuperDropPathRefusal.TooManyEntries;
            _pathBytes += SuperDropMacRules.Strict.GetByteCount(entry.Path);
            if (_pathBytes > SuperDropPaths.MaxTotalPathBytes) return SuperDropPathRefusal.TooMuchPath;
            var (rawComponents, refusal) = SuperDropPaths.Components(entry.Path);
            if (refusal is { } r) return r;
            var raw = rawComponents!;
            var rawKey = RawKey(entry.Path);
            if (_rawIndex.ContainsKey(rawKey)) return SuperDropPathRefusal.Duplicate;
            IReadOnlyList<string> parent = [];
            string? parentDisk = null;
            var isFolder = entry.Kind == SuperDropEntryKind.Folder;
            var isLink = entry.Kind == SuperDropEntryKind.Link;
            if (raw.Count > 1)
            {
                if (!_rawIndex.TryGetValue(RawKey(string.Join('/', raw.Take(raw.Count - 1))), out var at)) return SuperDropPathRefusal.ParentMissing;
                if (_rows[at].Source.Kind != SuperDropEntryKind.Folder) return SuperDropPathRefusal.ParentIsFile;
                parent = _rows[at].Components;
                parentDisk = _rows[at].DiskPath;
            }
            if (isLink && raw.Count == 1) return SuperDropPathRefusal.BadLink;
            if (isLink && !SuperDropLinkRules.IsWellFormed(entry.LinkTarget ?? "")) return SuperDropPathRefusal.BadLink;
            if (entry.Mac is { } mac)
            {
                if (mac.Big.Count > 0 && (isFolder || isLink)) return SuperDropPathRefusal.BadMacData;
                InlineTotal += SuperDropMacRules.InlineBytes(mac);
                BigTotal += SuperDropMacRules.BigBytes(mac);
                if (InlineTotal > SuperDropMacRules.MaxInlinePerTransfer || BigTotal > SuperDropMacRules.MaxBigPerTransfer) return SuperDropPathRefusal.BadMacData;
            }
            var (name, changed, collided, baseKey) = Map(raw[^1], parent, isFolder);
            if (collided && (isLink || _linkKeys.Contains(baseKey))) return SuperDropPathRefusal.BadLink;
            var mapped = parent.Append(name).ToList();
            var mappedLength = mapped.Sum(c => Rules.Length(c)) + mapped.Count - 1;
            if (mappedLength > _hardLimit) return SuperDropPathRefusal.PathTooLong;
            string? ownDiskName = null;
            if (entry.Mac?.TrueName is { } macName && Rules.Platform == SuperDropSystem.Mac && !changed)
            {
                if (raw.Count > 1 && SuperDropMacCodec.Substituted(macName) == raw[^1] && macName != raw[^1]) ownDiskName = macName;
            }
            string? diskPath = null;
            if (ownDiskName is not null || parentDisk is not null)
            {
                var head = parentDisk ?? string.Join('/', parent);
                var tail = ownDiskName ?? name;
                diskPath = head.Length == 0 ? tail : head + "/" + tail;
            }
            _rawIndex[rawKey] = _rows.Count;
            var mappedPath = string.Join('/', mapped);
            if (changed)
            {
                ChangedCount++;
                if (_changes.Count < MaxReported) _changes.Add(new SuperDropNameChange(entry.Path, mappedPath));
            }
            if (isLink)
            {
                LinkCount++;
                var onDisk = diskPath?.Split('/') ?? mapped.ToArray();
                _linkTable[SuperDropLinkRules.Key(onDisk)] = entry.LinkTarget!;
                _linkChecks.Add((onDisk, entry.LinkTarget!));
                _linkKeys.Add(baseKey);
            }
            else if (isFolder) FolderCount++;
            else
            {
                FileCount++;
                TotalSize += entry.StreamSize;
                LargestFile = Math.Max(LargestFile, entry.Size);
                if (TotalSize > SuperDropOffer.MaxSize) return SuperDropPathRefusal.SizeTooBig;
            }
            if (raw.Count == 1)
            {
                TopCount++;
                if (_firstTop.Count < SuperDropOffer.MaxItems) _firstTop.Add(new SuperDropOfferItem(entry.Path, isFolder));
            }
            _rows.Add(new Row
            {
                Path = mappedPath, Components = mapped, DiskPath = diskPath, Changed = changed,
                Source = entry with { Size = isFolder || isLink ? 0 : entry.Size },
            });
        }
        if (last)
        {
            IsComplete = true;
            foreach (var check in _linkChecks)
                if (!SuperDropLinkRules.IsSafe(check.Components, check.Target, _linkTable)) return SuperDropPathRefusal.BadLink;
            if (FileCount != _offer.Count || FolderCount != _offer.Folders || TotalSize != _offer.Size || TopCount != _offer.Top
                || !_firstTop.SequenceEqual(_offer.Items)) return SuperDropPathRefusal.NotAsOffered;
        }
        return null;
    }

    private static string RawKey(string path) => Convert.ToBase64String(Encoding.UTF8.GetBytes(path));

    private (string Name, bool Changed, bool Collided, string BaseKey) Map(string raw, IReadOnlyList<string> parent, bool isFolder)
    {
        var (name, changed) = Rules.Component(raw, parent.Count == 0);
        var used = parent.Sum(c => Rules.Length(c)) + parent.Count;
        var limit = Math.Max(Math.Min(SuperDropNameRules.MaxComponent, _budget - used - (isFolder ? SuperDropNameRules.FolderHeadroom : 0)), SuperDropNameRules.MinimumComponent);
        if (Rules.Length(name) > limit)
        {
            name = Rules.Cut(name, limit);
            changed = true;
        }
        var prefix = string.Join('/', parent.Select(SuperDropNameKey.Of));
        string KeyOf(string c) => prefix.Length == 0 ? SuperDropNameKey.Of(c) : prefix + "/" + SuperDropNameKey.Of(c);
        var baseKey = KeyOf(name);
        if (_taken.Contains(baseKey))
        {
            var n = Math.Max(_lastNumber.GetValueOrDefault(baseKey, 1), 1);
            string candidate;
            do
            {
                n++;
                candidate = Rules.Numbered(name, n, isFolder, Math.Min(limit, SuperDropNameRules.MaxComponent));
            } while (_taken.Contains(KeyOf(candidate)));
            _lastNumber[baseKey] = n;
            _taken.Add(KeyOf(candidate));
            return (candidate, true, true, baseKey);
        }
        _taken.Add(baseKey);
        return (name, changed, false, baseKey);
    }
}
