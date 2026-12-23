using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// The words of the map (§5, §17, §19.6) and the small rules that decide what a node says. Pure: the view only draws what this returns, and the
/// test state reports the same strings.
/// </summary>
public static class SuperDropMapText
{
    public const string ThisPc = "This PC";
    public const string AddedByAddress = SuperDropConnectText.AddedByAddress;
    public const string LookingForComputers = "Looking for computers…";
    public const string OpenOnAnother = "Open Super Drop on another computer on this network.";
    public const string OnAnotherNetwork = "On another network";
    public const string Blocked = "Blocked";

    /// <summary>The word for the system a computer runs (the hello's <c>os</c>): anything unknown is "Computer", never rejected.</summary>
    public static string SystemWord(SuperDropOS os) => os.IsMac ? "Mac" : os.IsWindows ? "Windows" : "Computer";

    /// <summary>
    /// The line under a computer's name: "Mac · NGF6UY64 · Wi-Fi" — or "Needs an update" / "Newer version" (§19.6) or "Added by address" (§19.4),
    /// which say more than the system does.
    /// </summary>
    public static string Subtitle(SuperDropHello hello, SuperDropRoadKind? road, SuperDropIncompatibility? incompatible, bool addedByAddress)
    {
        if (incompatible is not null) return incompatible.Subtitle;
        if (addedByAddress) return AddedByAddress;
        var parts = new List<string> { SystemWord(hello.OS), hello.Id.Short };
        if (road is { } kind && SuperDropRoads.Word(kind) is { } word) parts.Add(word);
        return string.Join(" · ", parts);
    }

    /// <summary>The line under this computer's own name.</summary>
    public static string MeSubtitle(SuperDropId id) => ThisPc + " · " + id.Short;

    /// <summary>What the map says about who can see this PC (§16.1); a Public network in Windows has its own sentence.</summary>
    public static string VisibilityText(SuperDropVisibilityState state) =>
        state.HiddenByPublicNetwork ? SuperDropVisibilityState.HiddenByPublicText
        : state.IsPending ? "Looking at the network…"
        : state.Mode.StateText();

    /// <summary>Everything a screen reader needs to know about a computer, in one sentence (§17.4).</summary>
    public static string NodeLabel(string name, SuperDropHello hello, SuperDropRoadKind? road, bool trusted, bool blocked, string? lookalikeOf,
        string? lastSeenText, bool anotherNetwork, SuperDropIncompatibility? incompatible, bool addedByAddress, string? reachedThrough = null)
    {
        var label = $"{name}, {SystemWord(hello.OS)}, ID {hello.Id.Short}";
        if (road is { } kind && SuperDropRoads.Word(kind) is { } word) label += $", reached over {word}";
        if (trusted) label += ", trusted";
        if (blocked) label += ", blocked";
        if (lookalikeOf is not null) label += ", " + SuperDropTrustText.LookalikeWarning(lookalikeOf);
        if (incompatible is not null) label += ", " + incompatible.Subtitle.ToLowerInvariant();
        if (addedByAddress) label += ", added by address";
        if (anotherNetwork) label += ", on another network, so files can’t be sent to it";
        else if (reachedThrough is not null) label += ", " + reachedThrough;
        else if (lastSeenText is not null) label += ", " + lastSeenText.ToLowerInvariant() + ", not on this network now, so files can’t be sent to it";
        return label;
    }

    public static string MeLabel(string name, SuperDropId id, string stateText) => $"{name}, this PC, ID {id.Short}, {stateText}";

    /// <summary>The sentence before the first real listen (Windows asks once). Shown on the map until the listener was started for real.</summary>
    public const string FirewallSentence = "Windows will ask once. Allow it, also for public networks if you use Super Drop there.";

    public const string FirewallBlockedSentence = "Windows Firewall blocks incoming connections to Super Explorer, so other computers can see this PC but cannot send it files.";
    public const string NewNetworkQuestion = "New network. Who can see this PC here?";
    public const string PublicNetworkQuestion = "This network is set to Public in Windows, so this PC is hidden here. Who can see this PC here?";
}

/// <summary>Map or list: the choice is remembered (settings name <c>superdrop-view</c>).</summary>
public enum SuperDropPage { Map, List, History }

/// <summary>The small settings of the feature itself (<c>superdrop</c>): has it ever been opened, which form was last shown, was the real listener started.</summary>
public sealed record SuperDropSettings(bool Used = false, SuperDropPage Page = SuperDropPage.Map, bool Listened = false)
{
    public const string Name = "superdrop";

    public string ToJson() => JsonSerializer.Serialize(new Dictionary<string, object>
    {
        ["used"] = Used, ["page"] = Page == SuperDropPage.List ? "list" : Page == SuperDropPage.History ? "history" : "map", ["listened"] = Listened,
    });

    /// <summary>A damaged file is a person who never opened it: the safe reading (nothing starts by itself).</summary>
    public static SuperDropSettings FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return new();
            bool Flag(string key) => root.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.True;
            var page = root.TryGetProperty("page", out var p) && p.ValueKind == JsonValueKind.String
                ? p.GetString() switch { "list" => SuperDropPage.List, "history" => SuperDropPage.History, _ => SuperDropPage.Map }
                : SuperDropPage.Map;
            return new(Flag("used"), page, Flag("listened"));
        }
        catch (JsonException) { return new(); }
    }
}

/// <summary>
/// Which DNS-SD service names stand for which computer (§1.3, §2.3): a computer can be announced by several services (one per road) and a
/// "gone" names only a service. The computer is gone when its last service is.
/// </summary>
public sealed class SuperDropServiceBook
{
    private readonly Dictionary<string, SuperDropId> _owner = new(StringComparer.Ordinal);
    private readonly Dictionary<string, IReadOnlyList<SuperDropRoad>> _roads = new(StringComparer.Ordinal);

    /// <summary>A service was found (or found again, changed). Returns the ID it names, and the ID it used to name if that was another one.</summary>
    public (SuperDropId Id, SuperDropId? Previous) Found(string service, SuperDropId id, IEnumerable<SuperDropRoad> roads)
    {
        SuperDropId? previous = _owner.TryGetValue(service, out var old) && old != id ? old : null;
        _owner[service] = id;
        _roads[service] = roads.ToList();
        return (id, previous);
    }

    /// <summary>A service went. Returns its computer and whether that computer still has another service; null when the service was unknown.</summary>
    public (SuperDropId Id, bool StillThere)? Gone(string service)
    {
        if (!_owner.Remove(service, out var id)) return null;
        _roads.Remove(service);
        return (id, _owner.ContainsValue(id));
    }

    /// <summary>The roads of every service of the computer: the map shows the best (§15.1).</summary>
    public IReadOnlyList<SuperDropRoad> RoadsOf(SuperDropId id) =>
        _owner.Where(p => p.Value == id).SelectMany(p => _roads.GetValueOrDefault(p.Key) ?? []).ToList();

    public bool Has(SuperDropId id) => _owner.ContainsValue(id);

    public IReadOnlyCollection<SuperDropId> Ids => _owner.Values.Distinct().ToList();
}

/// <summary>The size the map needs and how much the rings shrink to fit the room (the Mac's <c>Plan</c>, §5). A pane with less room scrolls.</summary>
public static class SuperDropMapPlan
{
    public const double LeastShrink = 0.88, SideMargin = 100, TopMargin = 70, BottomMargin = 150;

    /// <summary>How many rings the computers use: a slot's ring, or the distance of a hand placement rounded up; one at least.</summary>
    public static int Rings(IEnumerable<(int Slot, SuperDropPlacement? Placement)> peers)
    {
        var rings = 1;
        foreach (var (slot, placement) in peers)
        {
            var wanted = placement is { } p ? (int)Math.Ceiling(Math.Max(1, p.Distance) - 1e-9) : SuperDropMapSlots.Position(slot).Ring + 1;
            rings = Math.Max(rings, wanted);
        }
        return rings;
    }

    public static (double Width, double Height) Need(int rings, double shrink)
    {
        var span = Math.Max(0, rings - 1);
        return (2 * (SuperDropArrangement.FirstRadiusX * shrink + SuperDropArrangement.RingStepX * span + SideMargin),
                2 * (SuperDropArrangement.FirstRadiusY * shrink + SuperDropArrangement.RingStepY * span) + TopMargin + BottomMargin);
    }

    /// <summary>1 = all of the ring's own size, never more; never under <see cref="LeastShrink"/> (two blocks would touch).</summary>
    public static double Shrink(int rings, double roomWidth, double roomHeight)
    {
        var span = Math.Max(0, rings - 1);
        var byWidth = (roomWidth / 2 - SuperDropArrangement.RingStepX * span - SideMargin) / SuperDropArrangement.FirstRadiusX;
        var byHeight = ((roomHeight - TopMargin - BottomMargin) / 2 - SuperDropArrangement.RingStepY * span) / SuperDropArrangement.FirstRadiusY;
        var fit = Math.Min(byWidth, byHeight);
        return double.IsFinite(fit) ? Math.Max(LeastShrink, Math.Min(1, fit)) : 1;
    }
}

/// <summary>The list form of the same computers (§17.5): the rows are made from the same model, only sorted.</summary>
public enum SuperDropListColumn { Name, System, Id, Road, Status }

public sealed record SuperDropListRow(SuperDropId Id, string Name, string System, string ShortId, string Road, string Status, bool Offline, bool Trusted);

public static class SuperDropListSort
{
    public static IReadOnlyList<SuperDropListRow> Sorted(IEnumerable<SuperDropListRow> rows, SuperDropListColumn column, bool ascending)
    {
        string Key(SuperDropListRow r) => column switch
        {
            SuperDropListColumn.System => r.System,
            SuperDropListColumn.Id => r.ShortId,
            SuperDropListColumn.Road => r.Road,
            SuperDropListColumn.Status => r.Status,
            _ => r.Name,
        };
        var ordered = rows.OrderBy(r => Key(r), StringComparer.CurrentCultureIgnoreCase).ThenBy(r => r.Name, StringComparer.CurrentCultureIgnoreCase).ThenBy(r => r.Id.Text, StringComparer.Ordinal);
        return (ascending ? ordered : ordered.Reverse()).ToList();
    }
}

/// <summary>
/// The networks the end-to-end tests stand in for (<c>SE_SUPERDROP_NETWORK_ID</c>, only under <c>SE_E2E=1</c>): <c>home:private,cafe:public</c> are two
/// connections, <c>pending</c> a connection whose router is not known yet, <c>offline</c> none at all, an empty text a connection that cannot be told.
/// </summary>
public static class SuperDropFakeNetworks
{
    public const string Default = "default:private";

    /// <summary>The fingerprint a fake network has: 32 hex digits of a hash of its name, like a real one.</summary>
    public static string Fingerprint(string name) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes("e2e-network|" + name)))[..32].ToLowerInvariant();

    public static IReadOnlyList<SuperDropWindowsLink> Parse(string? text)
    {
        if (text is null) return Parse(Default);
        var trimmed = text.Trim();
        if (trimmed.Length == 0) return [new(SuperDropNetworkLink.Unknown, null)];
        var links = new List<SuperDropWindowsLink>();
        foreach (var part in trimmed.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
        {
            if (part == "offline") return [];
            if (part == "pending") { links.Add(new(SuperDropNetworkLink.Pending, null)); continue; }
            var colon = part.LastIndexOf(':');
            var name = colon > 0 ? part[..colon] : part;
            var category = colon > 0 ? part[(colon + 1)..].ToLowerInvariant() : "private";
            links.Add(new(new SuperDropNetworkLink(Fingerprint(name)), category == "public" ? true : category == "private" ? false : null));
        }
        return links;
    }
}
