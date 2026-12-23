using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>What the near lane (Bluetooth arranging, passing on) tells the map: where computers go, which are only "on another network", which are reached through another.</summary>
public sealed class SuperDropNearInputs
{
    /// <summary>NB13: the places the layout from distances gives (used only for a computer nobody placed by hand).</summary>
    public IReadOnlyDictionary<SuperDropId, SuperDropPlacement> LayoutPlaces { get; set; } = new Dictionary<SuperDropId, SuperDropPlacement>();
    /// <summary>NB13: trusted computers heard by Bluetooth in the last minute; one that is not on this network is drawn "On another network".</summary>
    public IReadOnlySet<SuperDropId> HeardTrusted { get; set; } = new HashSet<SuperDropId>();
    /// <summary>NB16: far computers (passed on) and the one they were reached through.</summary>
    public IReadOnlyDictionary<SuperDropId, (string Relay, int Steps)> Via { get; set; } = new Dictionary<SuperDropId, (string Relay, int Steps)>();
}

public sealed partial class SuperDropService
{
    /// <summary>Set by the near lane: "about 3 metres away" for a computer, or null.</summary>
    public Func<SuperDropId, string?>? DistanceWords { get; set; }
    public SuperDropNearInputs Near { get; } = new();
    /// <summary>A computer was put somewhere by hand (the first two become the anchors of the layout, §20.8).</summary>
    public event Action<SuperDropId>? HandPlaced;
    /// <summary>Reset Arrangement: the anchors go too (§20.9).</summary>
    public event Action? ArrangementReset;

    /// <summary>The near lane changed what it knows: the map follows.</summary>
    public void NearChanged()
    {
        Reconcile();
        Raise();
    }

    private void NearReconcile(SuperDropPeerBook book, SuperDropTrustBook trust, DateTimeOffset now)
    {
        // a trusted computer heard by Bluetooth (or passed on) that is not on this network is on the map, grey and dotted
        var wanted = Near.HeardTrusted.Concat(Near.Via.Keys).Distinct().Where(id => Identity is not null && id != Identity.Id).ToList();
        foreach (var id in wanted)
        {
            if (announced.ContainsKey(id) || book.Contains(id) || trust.TrustedEntry(id) is not { } entry) continue;
            var os = arrangement.Entry(id) is { } seen && SuperDropOSOf(seen) is { } known ? known : SuperDropOS.Windows;
            var name = entry.Name.Length == 0 ? SuperDropName.Fallback(id) : entry.Name;
            var hello = lastKnown.TryGetValue(id, out var last) ? last with { Name = name } : SuperDropHello.Create(id, name, os);
            book.MarkOffline(hello, now);
        }
        book.SetLayoutPlaces(Near.LayoutPlaces);
        book.SetAnotherNetwork(Near.HeardTrusted.Where(id => !Near.Via.ContainsKey(id)).ToHashSet());
        book.SetReachedThrough(Near.Via);
    }
}
