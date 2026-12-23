namespace SuperExplorer.Core.SuperDrop;

/// <summary>What a list entry is (rule book §12.1).</summary>
public enum SuperDropEntryKind { File, Folder, Link }

/// <summary>A big attribute (§12.4): its bytes follow the file's own in the stream.</summary>
public sealed record SuperDropBigAttribute(string Name, long Size);

/// <summary>The Mac data of an entry, <c>m</c> (§12.2). Dates are milliseconds since 1970. Windows applies the dates and the flags and keeps the rest (§12.9).</summary>
public sealed record SuperDropMacData
{
    public const int Hidden = 1, Locked = 2;
    public long? Created { get; init; }
    public long? Modified { get; init; }
    public int? Mode { get; init; }
    public int Flags { get; init; }
    public IReadOnlyDictionary<string, byte[]> Small { get; init; } = new Dictionary<string, byte[]>();
    public IReadOnlyList<SuperDropBigAttribute> Big { get; init; } = [];
    /// <summary>The entry's true last name, when it holds a control character (§12.6).</summary>
    public string? TrueName { get; init; }
}

/// <summary>One entry of the list (§9.10): <see cref="Path"/> as sent, components separated by '/'.</summary>
public sealed record SuperDropEntry(string Path, SuperDropEntryKind Kind, long Size = 0, string? LinkTarget = null, SuperDropMacData? Mac = null)
{
    /// <summary>The bytes of the entry's stream: the file's own and its big attributes (§12.4).</summary>
    public long StreamSize => Kind == SuperDropEntryKind.File ? Size + (Mac?.Big.Sum(b => b.Size) ?? 0) : 0;
}

/// <summary>An entry the receiver accepted, with the path it is written under on this system (§11), components separated by '/'.</summary>
public sealed record SuperDropPlannedEntry(int Index, SuperDropEntry Entry, string WrittenPath)
{
    /// <summary>The whole path as it is made on disk when it differs from <see cref="WrittenPath"/>: the true Mac name of this entry or of a folder above it (§12.6); null = the same.</summary>
    public string? DiskPath { get; init; }

    private readonly bool? _changed;

    /// <summary>The entry's own name was cleaned, shortened or numbered (§11.8). Set by the list checker; a folder above it that changed does not make this one changed. Without the checker: the paths differ.</summary>
    public bool Changed
    {
        get => _changed ?? !string.Equals(Entry.Path, WrittenPath, StringComparison.Ordinal);
        init => _changed = value;
    }
}
