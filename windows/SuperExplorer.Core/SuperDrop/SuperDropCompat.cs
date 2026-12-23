namespace SuperExplorer.Core.SuperDrop;

/// <summary>Which two computers work together, and which one needs the update (§19.5). Pure.</summary>
public readonly record struct SuperDropCompatibility(SuperDropCompatibilityKind Kind, int Version = 0)
{
    public bool Works => Kind == SuperDropCompatibilityKind.Works;

    /// <summary>The lists of protocol numbers two computers speak: the highest common one, else the one with the lower highest needs the update.</summary>
    public static SuperDropCompatibility Decide(IEnumerable<int> mine, IEnumerable<int> peer)
    {
        var a = mine.ToList();
        var b = peer.ToList();
        var common = a.Intersect(b).ToList();
        if (common.Count > 0) return new(SuperDropCompatibilityKind.Works, common.Max());
        if (a.Count == 0 || b.Count == 0) return new(SuperDropCompatibilityKind.PeerNeedsUpdate);
        return b.Max() > a.Max() ? new(SuperDropCompatibilityKind.ThisNeedsUpdate) : new(SuperDropCompatibilityKind.PeerNeedsUpdate);
    }

    /// <summary>From a TXT record: the other computer speaks every number from <paramref name="oldest"/> (absent or bad = 1) to <paramref name="newest"/> (<c>v</c>).</summary>
    public static SuperDropCompatibility Decide(IEnumerable<int> mine, int newest, int? oldest)
    {
        var low = SuperDropAppVersion.Oldest(oldest, newest);
        return Decide(mine, Enumerable.Range(low, newest - low + 1));
    }
}

public enum SuperDropCompatibilityKind { Works, PeerNeedsUpdate, ThisNeedsUpdate }

/// <summary>What this app has learned about a computer it cannot talk to (§19.6): the verdict and the version it said, when it said one.</summary>
public sealed record SuperDropIncompatibility(SuperDropCompatibility Verdict, string? AppVersion = null)
{
    public bool ThisNeedsUpdate => Verdict.Kind == SuperDropCompatibilityKind.ThisNeedsUpdate;

    /// <summary>"Needs an update" / "Newer version": the line under the node.</summary>
    public string Subtitle => ThisNeedsUpdate ? "Newer version" : "Needs an update";

    /// <summary>Why Send Files… is dimmed. <paramref name="computer"/> is "PC" on Windows.</summary>
    public string Reason(string name, string computer = "PC") =>
        ThisNeedsUpdate ? $"This {computer} needs an update to work with {name}."
        : AppVersion is { } v ? $"{name} has Super Explorer {v}, which can’t work with this one. It needs an update."
        : $"{name} has an older version of Super Explorer, which can’t work with this one. It needs an update.";
}
