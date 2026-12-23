namespace SuperExplorer.Core.SuperDrop;

/// <summary>The kind of road a line runs on (§15.1): what the person is told on the map and what the sender prefers. A smaller number is the better road.</summary>
public enum SuperDropRoadKind { Cable = 0, Wifi = 1, Other = 2 }

/// <summary>What the system calls an interface, as far as roads go (Windows: <c>IF_TYPE</c> of the adapter).</summary>
public enum SuperDropSystemType { WiredEthernet, Wifi, Loopback, Cellular, Other }

/// <summary>One road to a computer: a kind and (for a real connection) the adapter it is. The name is only for the log.</summary>
public sealed record SuperDropRoad(SuperDropRoadKind Kind, string Name = "");

public static class SuperDropRoads
{
    public static SuperDropRoadKind KindOf(SuperDropSystemType type) => type switch
    {
        SuperDropSystemType.WiredEthernet => SuperDropRoadKind.Cable,
        SuperDropSystemType.Wifi => SuperDropRoadKind.Wifi,
        _ => SuperDropRoadKind.Other,
    };

    public static string Token(SuperDropRoadKind kind) => kind switch { SuperDropRoadKind.Cable => "cable", SuperDropRoadKind.Wifi => "wifi", _ => "other" };

    public static SuperDropRoadKind? FromToken(string token) => token switch
    {
        "cable" => SuperDropRoadKind.Cable, "wifi" => SuperDropRoadKind.Wifi, "other" => SuperDropRoadKind.Other, _ => null,
    };

    /// <summary>The word the map shows; null for <c>Other</c> (nothing is shown when the road cannot be told).</summary>
    public static string? Word(SuperDropRoadKind kind) => kind switch { SuperDropRoadKind.Cable => "Cable", SuperDropRoadKind.Wifi => "Wi-Fi", _ => null };

    /// <summary>The roads to try, best first (§15.1): cable, then Wi-Fi, then the rest; repeats collapse, ties keep the order the system gave.</summary>
    public static IReadOnlyList<SuperDropRoad> Ordered(IEnumerable<SuperDropRoad> roads) =>
        roads.Distinct().Select((r, i) => (r, i)).OrderBy(p => p.r.Kind).ThenBy(p => p.i).Select(p => p.r).ToList();

    /// <summary>The best kind among the roads (what the map shows): null when there is none.</summary>
    public static SuperDropRoadKind? Best(IEnumerable<SuperDropRoad> roads)
    {
        SuperDropRoadKind? best = null;
        foreach (var r in roads) if (best is null || r.Kind < best) best = r.Kind;
        return best;
    }

    /// <summary>What the map shows for a computer: Cable when a cable is among its roads (even with Wi-Fi up too), Wi-Fi when that is the best, null for anything else.</summary>
    public static SuperDropRoadKind? Shown(IEnumerable<SuperDropRoad> roads) => Best(roads) is { } best and not SuperDropRoadKind.Other ? best : null;

    /// <summary>"12 MB/s over Cable": the row's speed line with the road (nothing is added when the road cannot be told).</summary>
    public static string Line(string speed, SuperDropRoadKind? road) => road is { } kind && Word(kind) is { } word ? speed + " over " + word : speed;
}
