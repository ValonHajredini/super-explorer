namespace SuperExplorer.Core.SuperDrop;

/// <summary>A computer on the map (§5): what its hello said, plus the place the map gave it.</summary>
public sealed class SuperDropPeer
{
    public SuperDropHello Hello { get; internal set; }
    /// <summary>The automatic place (a slot number), kept for the session.</summary>
    public int Slot { get; internal set; }
    /// <summary>Where the person put it by hand (§17.1), or null.</summary>
    public SuperDropPlacement? Placement { get; internal set; }
    /// <summary>Null = it announces now. A date = a trusted computer that stopped announcing: it stays, grey (§17.3).</summary>
    public DateTimeOffset? LastSeen { get; internal set; }
    /// <summary>Where the layout from Bluetooth distances puts it (NB13), or null.</summary>
    public SuperDropPlacement? LayoutPlace { get; internal set; }
    /// <summary>NB13: heard by Bluetooth, trusted, not on this network's map.</summary>
    public bool AnotherNetwork { get; internal set; }
    /// <summary>NB16: the relay's name text (empty = "another computer"), or null when not passed on.</summary>
    public string? ReachedThrough { get; internal set; }
    public int Steps { get; internal set; }

    public SuperDropPeer(SuperDropHello hello, int slot, SuperDropPlacement? placement = null, DateTimeOffset? lastSeen = null)
    {
        Hello = hello;
        Slot = slot;
        Placement = placement;
        LastSeen = lastSeen;
    }

    /// <summary>The place the map draws it at: the person's hand, else the layout, else null (its slot).</summary>
    public SuperDropPlacement? ShownPlace => Placement ?? LayoutPlace;
    public SuperDropId Id => Hello.Id;
    public bool IsOffline => LastSeen is not null && ReachedThrough is null;

    public SuperDropPeer Copy() => (SuperDropPeer)MemberwiseClone();
}

public enum SuperDropPeerChangeKind { Added, Updated, Removed, Unchanged }

public readonly record struct SuperDropPeerChange(SuperDropPeerChangeKind Kind, SuperDropId? Id = null)
{
    public static readonly SuperDropPeerChange Unchanged = new(SuperDropPeerChangeKind.Unchanged);
}

/// <summary>The computers found on the network, by ID (§2.3): at most 100, one per ID, several services for one ID are one computer.</summary>
public sealed class SuperDropPeerBook
{
    public const int MaxPeers = 100;

    private readonly Dictionary<SuperDropId, SuperDropPeer> _peers = new();
    private Dictionary<SuperDropId, SuperDropPlacement> _placements = new();

    /// <summary>The computer that is me: never in the book.</summary>
    public SuperDropId Me { get; }

    public SuperDropPeerBook(SuperDropId me) => Me = me;

    public int Count => _peers.Count;
    public SuperDropPeer? Peer(SuperDropId id) => _peers.GetValueOrDefault(id);
    public bool Contains(SuperDropId id) => _peers.ContainsKey(id);

    /// <summary>The peers in the order of their places.</summary>
    public IReadOnlyList<SuperDropPeer> Ordered => _peers.Values.OrderBy(p => p.Slot).ThenBy(p => p.Id.Text, StringComparer.Ordinal).ToList();

    /// <summary>The places the person chose, by ID; a computer that appears takes its place at once.</summary>
    public IReadOnlyDictionary<SuperDropId, SuperDropPlacement> Placements
    {
        get => _placements;
        set
        {
            _placements = new Dictionary<SuperDropId, SuperDropPlacement>(value);
            ApplyPlacements();
        }
    }

    private HashSet<int> TakenSlots(SuperDropId? excluding = null) =>
        _peers.Values.Where(p => p.Placement is null && p.Id != excluding).Select(p => p.Slot).ToHashSet();

    public IReadOnlyList<SuperDropPoint> PlacedPoints(SuperDropId? excluding = null, SuperDropArrangement? arrangement = null)
    {
        arrangement ??= new SuperDropArrangement();
        return _peers.Values.Where(p => p.Placement is not null && p.Id != excluding).Select(p => arrangement.Point(p.Placement!.Value)).ToList();
    }

    private int FreeSlot(SuperDropId? excluding = null) => new SuperDropArrangement().NextFreeSlot(TakenSlots(excluding), PlacedPoints(excluding));

    private void ApplyPlacements()
    {
        foreach (var id in _peers.Keys.OrderBy(k => k.Text, StringComparer.Ordinal).ToList())
        {
            SuperDropPlacement? wanted = _placements.TryGetValue(id, out var w) ? w : null;
            if (_peers[id].Placement == wanted) continue;
            _peers[id].Placement = wanted;
            if (wanted is null) _peers[id].Slot = FreeSlot(id);
        }
    }

    /// <summary>A computer announced (or announced again). Me is ignored. A known one keeps its slot; coming back after being grey is an update.</summary>
    public SuperDropPeerChange Upsert(SuperDropHello hello)
    {
        if (hello.Id == Me) return SuperDropPeerChange.Unchanged;
        if (_peers.TryGetValue(hello.Id, out var known))
        {
            if (known.Hello == hello && known.LastSeen is null) return SuperDropPeerChange.Unchanged;
            known.Hello = hello;
            known.LastSeen = null;
            return new(SuperDropPeerChangeKind.Updated, hello.Id);
        }
        if (_peers.Count >= MaxPeers) return SuperDropPeerChange.Unchanged;
        _peers[hello.Id] = new SuperDropPeer(hello, FreeSlot(), _placements.TryGetValue(hello.Id, out var p) ? p : null);
        return new(SuperDropPeerChangeKind.Added, hello.Id);
    }

    /// <summary>A trusted computer that is not announcing now (§17.3): on the map, grey, with the time it was last seen.</summary>
    public SuperDropPeerChange MarkOffline(SuperDropHello hello, DateTimeOffset lastSeen)
    {
        if (hello.Id == Me) return SuperDropPeerChange.Unchanged;
        if (_peers.TryGetValue(hello.Id, out var known))
        {
            if (known.LastSeen == lastSeen) return SuperDropPeerChange.Unchanged;
            known.LastSeen = lastSeen;
            return new(SuperDropPeerChangeKind.Updated, hello.Id);
        }
        if (_peers.Count >= MaxPeers) return SuperDropPeerChange.Unchanged;
        _peers[hello.Id] = new SuperDropPeer(hello, FreeSlot(), _placements.TryGetValue(hello.Id, out var p) ? p : null, lastSeen);
        return new(SuperDropPeerChangeKind.Added, hello.Id);
    }

    public SuperDropPeerChange Remove(SuperDropId id) =>
        _peers.Remove(id) ? new(SuperDropPeerChangeKind.Removed, id) : SuperDropPeerChange.Unchanged;

    /// <summary>Reset Arrangement (§17.1): nobody is hand-placed any more; those who were take the lowest free slots, in the order of their old slots.</summary>
    public void ResetPlacements()
    {
        var placed = _peers.Values.Where(p => p.Placement is not null).OrderBy(p => p.Slot).ThenBy(p => p.Id.Text, StringComparer.Ordinal).Select(p => p.Id).ToList();
        _placements = new();
        foreach (var id in placed) _peers[id].Placement = null;
        foreach (var id in placed) _peers[id].Slot = FreeSlot(id);
    }

    /// <summary>NB13: the places the layout gives; returns whether anything changed.</summary>
    public bool SetLayoutPlaces(IReadOnlyDictionary<SuperDropId, SuperDropPlacement> places)
    {
        var changed = false;
        foreach (var peer in _peers.Values)
        {
            SuperDropPlacement? now = places.TryGetValue(peer.Id, out var p) ? p : null;
            if (peer.LayoutPlace != now) { peer.LayoutPlace = now; changed = true; }
        }
        return changed;
    }

    /// <summary>NB13: computers heard by Bluetooth that are grey are drawn "On another network".</summary>
    public bool SetAnotherNetwork(ISet<SuperDropId> ids)
    {
        var changed = false;
        foreach (var peer in _peers.Values)
        {
            var now = ids.Contains(peer.Id) && peer.IsOffline;
            if (peer.AnotherNetwork != now) { peer.AnotherNetwork = now; changed = true; }
        }
        return changed;
    }

    /// <summary>NB16: which grey computers are reached through another, and how.</summary>
    public bool SetReachedThrough(IReadOnlyDictionary<SuperDropId, (string Relay, int Steps)> via)
    {
        var changed = false;
        foreach (var peer in _peers.Values)
        {
            (string Relay, int Steps)? now = peer.LastSeen is not null && via.TryGetValue(peer.Id, out var v) ? v : null;
            if (peer.ReachedThrough != now?.Relay || peer.Steps != (now?.Steps ?? 0))
            {
                peer.ReachedThrough = now?.Relay;
                peer.Steps = now?.Steps ?? 0;
                changed = true;
            }
        }
        return changed;
    }
}
