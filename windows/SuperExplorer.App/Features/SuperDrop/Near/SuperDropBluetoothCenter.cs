using System.Text.Json;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Radio;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>What the Bluetooth switch remembers (<c>superdrop-bluetooth.json</c>). Off by default.</summary>
public sealed record SuperDropBluetoothStored(bool Enabled = false, bool OfferDismissed = false, bool ArrangeOfferDismissed = false, bool ArrangeByDistance = false, IReadOnlyList<string>? Anchors = null)
{
    public const string Name = "superdrop-bluetooth";
    public IReadOnlyList<string> AnchorList => Anchors ?? [];

    public static SuperDropBluetoothStored FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new();
        try
        {
            using var document = JsonDocument.Parse(json);
            var o = document.RootElement;
            if (o.ValueKind != JsonValueKind.Object) return new();
            bool Flag(string n) => o.TryGetProperty(n, out var v) && v.ValueKind == JsonValueKind.True;
            var anchors = o.TryGetProperty("anchors", out var a) && a.ValueKind == JsonValueKind.Array
                ? a.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String).Select(x => x.GetString()!).Take(2).ToList() : [];
            return new(Flag("enabled"), Flag("offerDismissed"), Flag("arrangeOfferDismissed"), Flag("arrangeByDistance"), anchors);
        }
        catch (JsonException) { return new(); }
    }

    public string ToJson() => JsonSerializer.Serialize(new { enabled = Enabled, offerDismissed = OfferDismissed, arrangeOfferDismissed = ArrangeOfferDismissed, arrangeByDistance = ArrangeByDistance, anchors = AnchorList });
}

/// <summary>
/// NB13 (rule book §20): Bluetooth finds and measures, it never carries a file and never names a computer. <b>Nothing here exists before the person turns the switch on</b>:
/// no radio object is made, nothing is advertised or scanned, the counters in the test state stay 0. Then: this PC's signal key S, the rotating token it advertises, what it hears
/// (a stranger is counted, never drawn), the pair filters and the layout, and the short signal lines (§20.4) that hand keys, tokens and <c>near</c> over the ordinary TLS line.
/// Everything here runs on the UI thread except the <see cref="ISuperDropSignalHost"/> members, which read a snapshot.
/// </summary>
public sealed class SuperDropBluetoothCenter : ISuperDropSignalHost
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<AppServices, SuperDropBluetoothCenter> All = [];
    public static SuperDropBluetoothCenter For(AppServices services) => All.GetValue(services, s => new SuperDropBluetoothCenter(s));

    /// <summary>How long a computer heard by Bluetooth counts as "here now" (§20.9).</summary>
    public const double HereSeconds = 60.0;

    private readonly AppServices services;
    private readonly SuperDropService service;
    private readonly DispatcherQueue queue;
    private readonly SuperDropSettingsFiles files;
    private readonly bool e2e;
    private readonly SuperDropSignalStore signalStore;
    private readonly SuperDropRadioCounters counters = new();
    private SuperDropBluetoothStored stored;
    private ISuperDropLinkRadio? radio;
    private DispatcherQueueTimer? timer;
    private SuperDropRangeBook ranges = new();
    private readonly Dictionary<string, double> lastHeard = [];
    private SuperDropRangeBook tokenRanges = new();
    private readonly Dictionary<string, double> tokenLast = [];
    private readonly HashSet<string> strangerTokens = [];
    private readonly Dictionary<string, (string? Id, double At)> resolved = [];
    private readonly Dictionary<string, (ulong Epoch, IReadOnlyList<string> Tokens)> told = [];
    private readonly Dictionary<string, double> lastPull = [], lastNear = [];
    private readonly Dictionary<string, SuperDropMetrePoint> shown = [];
    private readonly Dictionary<string, (SuperDropMetrePoint Metres, SuperDropPlacement Place)> settledPlaces = [];
    private readonly Dictionary<string, ulong> lastEpochPull = [];
    private readonly Dictionary<string, List<double>> handOvers = [];
    private readonly HashSet<string> inFlight = [];
    private IReadOnlyDictionary<SuperDropId, SuperDropPlacement> layoutPlaces = new Dictionary<SuperDropId, SuperDropPlacement>();
    private IReadOnlyDictionary<SuperDropId, double> distances = new Dictionary<SuperDropId, double>();
    private HashSet<SuperDropId> heardTrusted = [];
    private HashSet<string> knownTrusted = [];
    private SuperDropRadioState radioState = SuperDropRadioState.Unknown;
    private string? advertisedHex;
    private ulong? advertisedEpoch;
    private bool listening, dirty;
    private int mapVisible;
    private double lastLayout, unresolvedAt, clockOffset;
    private readonly List<string> moveLog = [];
    private int seen, strangers;
    private readonly HashSet<WindowContext> mapWindows = [];

    // counters for the test state
    private int signalLinesOpened, signalLinesAnswered, nearsReceived, nearsSent, keysHandedOver, keysStored, withdrawals, layouts, layoutMoves, linksOpened;
    private string? privacyOpened;

    // the snapshot the signal lines read off the UI thread
    private readonly object snapshotGate = new();
    private Snapshot snapshot = new();

    private sealed class Snapshot
    {
        public bool Enabled, Advertising;
        public byte[]? OwnKey;
        public ulong Epoch;
        public IReadOnlyList<string> Tokens = [];
        public Dictionary<string, NearInfo> Near = [];
        public SuperDropVisibility Mode = SuperDropVisibility.Nobody;
        public List<double> LineStarts = [];
        public Dictionary<string, double> LastLineFrom = [];
    }

    private sealed record NearInfo(double Metres, int Samples, bool Everyone);

    private SuperDropBluetoothCenter(AppServices services)
    {
        this.services = services;
        service = SuperDropService.For(services);
        queue = DispatcherQueue.GetForCurrentThread();
        e2e = services.Environment.IsE2E;
        files = new SuperDropSettingsFiles(services.Environment.UserData);
        stored = SuperDropBluetoothStored.FromJson(files.Read(SuperDropBluetoothStored.Name));
        signalStore = new SuperDropSignalStore(new SuperDropSignalFile(Path.Combine(services.Environment.UserData, "superdrop", "signal.json")));
        knownTrusted = service.Trust.Book().Trusted.Select(t => t.Id.Text).ToHashSet();
        service.Changed += OnServiceChanged;
        service.HandPlaced += HandPlaced;
        service.ArrangementReset += ResetAnchors;
        service.DistanceWords = DistanceWords;
        SuperDropSeams.MapShown += OnMapShown;
        SuperDropSeams.Refreshed += () => { if (!posting) Posted(); };   // a card opening or closing changes whether an offer may be shown
    }

    private bool posting;

    internal static SuperDropId? ParseId(string? text) => SuperDropId.TryParse(text, out var id) ? id : null;

    public SuperDropBluetoothStored Stored => stored;
    public bool Enabled => stored.Enabled;
    public bool ArrangeByDistance => stored.ArrangeByDistance;
    public SuperDropRadioCounters Counters => counters;
    public SuperDropRadioState RadioState => radioState;
    public bool CanAdvertise => radio is null || !radio.AdvertisingFailed;
    public bool Advertising => advertisedHex is not null;
    public bool Listening => listening;
    public double Now => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0 + clockOffset;
    public ulong Epoch => SuperDropSignal.Epoch(Now);
    public int SeenCount => seen;
    public IReadOnlyDictionary<SuperDropId, double> Distances => distances;
    public IReadOnlySet<SuperDropId> HeardTrusted => heardTrusted;
    public int MapVisible => mapVisible;
    public SuperDropSignalStore SignalStore => signalStore;
    public ISuperDropLinkRadio? Radio => radio;

    private Func<string, string?> EnvironmentReader => name => e2e ? Environment.GetEnvironmentVariable(name) : null;

    // ---- the switch

    public void SetEnabled(bool on)
    {
        if (stored.Enabled == on) return;
        stored = stored with { Enabled = on };
        Save();
        Reconcile();
        Posted();
        service.NearChanged();
    }

    public void SetArrangeByDistance(bool on)
    {
        if (stored.ArrangeByDistance == on) return;
        stored = stored with { ArrangeByDistance = on };
        if (!on) { stored = stored with { Anchors = [] }; shown.Clear(); settledPlaces.Clear(); }
        Save();
        dirty = true;
        lastLayout = 0;
        if (on) ApplyLayout(); else PublishLayout(new Dictionary<SuperDropId, SuperDropPlacement>());
        Posted();
    }

    public void DismissOffer() { stored = stored with { OfferDismissed = true }; Save(); Posted(); }
    public void DismissArrangeOffer() { stored = stored with { ArrangeOfferDismissed = true }; Save(); Posted(); }
    private void Save() => files.Write(SuperDropBluetoothStored.Name, stored.ToJson());

    /// <summary>The clock moves on (a test lets an epoch pass).</summary>
    public void MoveClock(double seconds)
    {
        clockOffset += seconds;
        Tick();
    }

    // ---- the radio exists only while the switch is on (and Super Drop runs)

    /// <summary>Called when the service started, when the visibility or the switch changed, and by the clock.</summary>
    public void Reconcile()
    {
        var wanted = stored.Enabled && service.Started && service.Identity is not null;
        if (wanted && radio is null)
        {
            var made = SuperDropRadios.CreateRadio(EnvironmentReader, counters);
            made.OnHeard = (bytes, rssi) => queue.TryEnqueue(() => Heard(bytes, rssi));
            made.OnState = state => queue.TryEnqueue(() => { radioState = state; Reconcile(); service.NearChanged(); });
            made.OnIncomingLink = link => queue.TryEnqueue(() => IncomingLink?.Invoke(link));
            radio = made;
            radioState = made.State;
            timer = queue.CreateTimer();
            timer.Interval = TimeSpan.FromSeconds(1);
            timer.Tick += (_, _) => Tick();
            timer.Start();
        }
        else if (!wanted && radio is not null) TearDown();
        if (radio is null)
        {
            lock (snapshotGate) snapshot = new();
            return;
        }
        var mode = service.Visibility;
        var advertise = radio.State == SuperDropRadioState.Ready && mode != SuperDropVisibility.Nobody;
        if (advertise)
        {
            var key = signalStore.Own();
            var e = Epoch;
            var bytes = SuperDropSignal.Advertisement(key, e);
            var hex = SuperDropSignal.Hex(bytes);
            if (hex != advertisedHex)
            {
                radio.SetAdvertisement(bytes);
                advertisedHex = hex;
                advertisedEpoch = e;
            }
            var tokens = new[] { SuperDropSignal.AdvertisedTokenHex(key, e), SuperDropSignal.AdvertisedTokenHex(key, e + 1) };
            lock (snapshotGate) { snapshot.Enabled = true; snapshot.OwnKey = key; snapshot.Advertising = true; snapshot.Epoch = e; snapshot.Tokens = tokens; snapshot.Mode = mode; }
        }
        else
        {
            if (advertisedHex is not null) radio.SetAdvertisement(null);
            advertisedHex = null;
            advertisedEpoch = null;
            lock (snapshotGate) { snapshot.Enabled = true; snapshot.OwnKey = signalStore.OwnIfAny(); snapshot.Advertising = false; snapshot.Tokens = []; snapshot.Mode = mode; }
        }
        var listen = radio.State == SuperDropRadioState.Ready && mapVisible > 0;
        if (listen != listening) { radio.SetListening(listen); listening = listen; }
    }

    private void TearDown()
    {
        timer?.Stop();
        timer = null;
        radio?.SetAdvertisement(null);
        radio?.SetListening(false);
        radio?.Stop();
        radio = null;
        advertisedHex = null;
        advertisedEpoch = null;
        listening = false;
        radioState = SuperDropRadioState.Unknown;
        ranges = new();
        tokenRanges = new();
        tokenLast.Clear();
        lastHeard.Clear();
        resolved.Clear();
        told.Clear();
        shown.Clear();
        settledPlaces.Clear();
        distances = new Dictionary<SuperDropId, double>();
        heardTrusted = [];
        seen = 0;
        strangerTokens.Clear();
        strangers = 0;
        lock (snapshotGate) snapshot = new();
        service.Near.HeardTrusted = new HashSet<SuperDropId>();
        PublishLayout(new Dictionary<SuperDropId, SuperDropPlacement>());
        Teardown?.Invoke();
    }

    /// <summary>The radio went away (the switch was turned off): whatever was built on it lets go.</summary>
    public event Action? Teardown;
    /// <summary>A link arrived on the radio: the share channel or a passing-on link (the first frame says which).</summary>
    public Action<ISuperDropRadioLink>? IncomingLink { get; set; }

    private void OnMapShown(WindowContext window, bool shownNow)
    {
        if (shownNow) mapWindows.Add(window); else mapWindows.Remove(window);
        mapVisible = mapWindows.Count;
        Reconcile();
    }

    public void OpenPrivacySettings()
    {
        privacyOpened = "ms-settings:bluetooth";
        if (e2e) return;
        _ = Windows.System.Launcher.LaunchUriAsync(new Uri(privacyOpened));
    }

    /// <summary>The plain words under the switch when Bluetooth cannot be used (§20.1); null while it works or is off.</summary>
    public string? ProblemText => !stored.Enabled ? null : radioState switch
    {
        SuperDropRadioState.Off => "Bluetooth is turned off on this PC. Turn it on in Windows Settings.",
        SuperDropRadioState.Unauthorized => "Windows does not let Super Explorer use Bluetooth. You can allow it in Windows Settings ▸ Privacy.",
        SuperDropRadioState.Unsupported => "This PC has no Bluetooth that can be used for this.",
        _ => null,
    };

    public bool ProblemIsPermission => stored.Enabled && radioState == SuperDropRadioState.Unauthorized;

    /// <summary>One sentence when this PC's adapter listens but cannot advertise (measured on a PC whose advertising stayed "Created").</summary>
    public string? ListenOnlyText => stored.Enabled && radio is { AdvertisingFailed: true }
        ? "This PC’s Bluetooth can listen but not announce itself, so other computers will not see it by Bluetooth. This PC still sees them." : null;

    // ---- hearing

    private void Heard(byte[] advertisement, int rssi)
    {
        if (radio is null || !SuperDropSignal.IsSignal(advertisement)) return;
        var hex = SuperDropSignal.Hex(advertisement);
        var t = Now;
        NoteToken(advertisement, rssi, t);
        string? who;
        if (resolved.TryGetValue(hex, out var known) && (known.Id is not null || t - known.At < 5)) who = known.Id;
        else
        {
            who = Resolve(advertisement);
            if (resolved.Count > 600) resolved.Clear();
            resolved[hex] = (who, t);
        }
        if (who is not null)
        {
            ranges.Add(who, rssi);
            lastHeard[who] = t;
            dirty = true;
        }
        else
        {
            if (strangerTokens.Count < 5000) strangerTokens.Add(hex);
            unresolvedAt = t;
        }
    }

    private string? Resolve(byte[] advertisement)
    {
        if (SuperDropSignal.Resolve(signalStore.Held(), Now, advertisement) is { } id) return id;
        var e = Epoch;
        var current = new Dictionary<string, IReadOnlyList<string>>();
        foreach (var (peer, entry) in told) if (entry.Epoch + 1 >= e) current[peer] = entry.Tokens;
        return SuperDropSignal.Resolve(current, advertisement);
    }

    private void NoteToken(byte[] advertisement, int rssi, double t)
    {
        var token = SuperDropRadioBytes.Hex(advertisement.AsSpan(SuperDropSignal.Magic.Length, SuperDropPassOn.TokenBytes));
        if (OwnTokenSet().Contains(token)) return;
        if (!tokenLast.ContainsKey(token) && tokenLast.Count >= 64) return;
        tokenRanges.Add(token, rssi);
        tokenLast[token] = t;
    }

    // ---- what the passing on needs from the radio (NB16)

    public ISet<string> OwnTokenSet()
    {
        if (signalStore.OwnIfAny() is not { } key) return new HashSet<string>();
        var e = Epoch;
        return new HashSet<string> { SuperDropSignal.AdvertisedTokenHex(key, e - 1), SuperDropSignal.AdvertisedTokenHex(key, e), SuperDropSignal.AdvertisedTokenHex(key, e + 1) };
    }

    public byte[]? OwnTokenNow() => signalStore.OwnIfAny() is { } key ? SuperDropSignal.Token(key, Epoch).AsSpan(0, SuperDropPassOn.TokenBytes).ToArray() : null;

    public IReadOnlySet<string> HeardTokens => tokenLast.Keys.ToHashSet();

    public IReadOnlyList<(byte[] Token, double Metres)> MeasuredTokens() => tokenRanges.Heard
        .Where(p => p.Value.Known is not null && SuperDropRadioBytes.FromHex(p.Key) is not null)
        .Select(p => (SuperDropRadioBytes.FromHex(p.Key)!, p.Value.Known!.Value)).OrderBy(x => x.Item2).ToList();

    /// <summary>The tokens a computer this PC holds the key of advertises in the epochs around now: how a far computer's token is recognised (§23.2).</summary>
    public ISet<string> WindowTokens(SuperDropId id)
    {
        if (!signalStore.Held().TryGetValue(id.Text, out var key)) return new HashSet<string>();
        var e = Epoch;
        return new HashSet<string> { SuperDropSignal.AdvertisedTokenHex(key, e - 1), SuperDropSignal.AdvertisedTokenHex(key, e), SuperDropSignal.AdvertisedTokenHex(key, e + 1) };
    }

    /// <summary>The computer a 12-byte token (hex) belongs to, by the same resolver as a direct advertisement, or null.</summary>
    public string? ResolveToken(string hex) => SuperDropRadioBytes.FromHex(hex) is { } bytes
        ? Resolve(SuperDropRadioBytes.Join(SuperDropSignal.Magic, bytes, new byte[SuperDropSignal.AdvertisementBytes - SuperDropSignal.Magic.Length - bytes.Length])) : null;

    public bool CanLink => radio is { State: SuperDropRadioState.Ready };
    public bool SharingAllowed => stored.Enabled && radio is not null && advertisedHex is not null;
    public void FarChanged() => dirty = true;

    public async Task<ISuperDropRadioLink?> OpenLinkAsync(SuperDropId id)
    {
        if (radio is not { State: SuperDropRadioState.Ready } r) return null;
        linksOpened++;
        return await r.ConnectAsync(advertisement => Resolve(advertisement) == id.Text).ConfigureAwait(true);
    }

    public async Task<ISuperDropRadioLink?> OpenLinkToTokenAsync(byte[] token)
    {
        if (radio is not { State: SuperDropRadioState.Ready } r) return null;
        return await r.ConnectAsync(advertisement => advertisement.Length >= 4 + token.Length && advertisement.AsSpan(4, token.Length).SequenceEqual(token)).ConfigureAwait(true);
    }

    // ---- the clock (once a second while the radio exists)

    public event Action? Ticked;

    private void Tick()
    {
        if (radio is null) return;
        var t = Now;
        if (Epoch != advertisedEpoch) Reconcile();
        var live = lastHeard.Where(p => t - p.Value < HereSeconds).Select(p => p.Key).ToHashSet();
        foreach (var gone in lastHeard.Keys.Where(k => !live.Contains(k)).ToList()) { lastHeard.Remove(gone); ranges.Forget(gone); }
        foreach (var gone in tokenLast.Keys.Where(k => t - tokenLast[k] >= HereSeconds).ToList()) { tokenLast.Remove(gone); tokenRanges.Forget(gone); }
        var wasDirty = dirty;
        if (dirty || live.Count != distances.Count) RefreshKnown(live);
        if (stored.ArrangeByDistance && wasDirty && t - lastLayout >= 2) ApplyLayout();
        PullIfDue(t);
        Ticked?.Invoke();
        Posted();
    }

    private void RefreshKnown(HashSet<string> live)
    {
        dirty = false;
        var map = new Dictionary<SuperDropId, double>();
        var near = new Dictionary<string, NearInfo>();
        foreach (var (speaker, filter) in ranges.Heard)
        {
            if (ParseId(speaker) is not { } id || filter.Known is not { } d) continue;
            map[id] = d;
            var everyone = service.Peers.FirstOrDefault(p => p.Id == id)?.Hello.Visibility == SuperDropWireVisibility.Everyone;
            near[speaker] = new NearInfo(Math.Round(d * 10) / 10, filter.Samples, everyone);
        }
        if (!map.OrderBy(p => p.Key.Text).SequenceEqual(distances.OrderBy(p => p.Key.Text))) distances = map;
        var trustBook = service.Trust.Book();
        var trusted = live.Select(ParseId).Where(id => id is not null && trustBook.IsTrusted(id)).Select(id => id!).ToHashSet();
        if (!trusted.SetEquals(heardTrusted)) { heardTrusted = trusted; PublishNear(); }
        var onMap = service.Peers.Select(p => p.Id).ToHashSet();
        var count = map.Keys.Count(onMap.Contains) + 1;
        if (count != seen) seen = count;
        strangers = strangerTokens.Count;
        lock (snapshotGate) snapshot.Near = near;
    }

    private void PublishNear()
    {
        service.Near.HeardTrusted = new HashSet<SuperDropId>(heardTrusted);
        service.NearChanged();
    }

    private void PublishLayout(IReadOnlyDictionary<SuperDropId, SuperDropPlacement> places)
    {
        layoutPlaces = places;
        service.Near.LayoutPlaces = places;
        service.NearChanged();
    }

    // ---- the layout (§20.6-§20.8)

    /// <summary>A question or a pairing card is open, or something is being sent: the map's words must not be covered by an offer (the map shows one line at a time).</summary>
    public bool Busy
    {
        get
        {
            var exchanges = SuperDropExchanges.For(services);
            if (exchanges.OpenQuestions.Count > 0 || exchanges.OpenPairingRequests.Count > 0) return true;
            if (exchanges.Engine?.Pairings.Any(p => p.Result is null) == true) return true;
            return exchanges.Engine?.Outgoing.Any(o => o.State is SuperDropOutgoingState.Preparing or SuperDropOutgoingState.Waiting or SuperDropOutgoingState.Sending
                or SuperDropOutgoingState.Paused or SuperDropOutgoingState.NoContact) == true;
        }
    }

    public bool ArrangeOfferShown => !Busy && stored.Enabled && !stored.ArrangeByDistance && !stored.ArrangeOfferDismissed && seen >= 3;
    public bool BluetoothOfferShown => !Busy && !stored.Enabled && !stored.OfferDismissed && service.IsInUse && service.Peers.Count >= 3; // only once there are computers to arrange (as on the Mac)

    /// <summary>Extra distances other lanes know (§23.10: passed-on ones, each step half as much): (a, b, metres, factor).</summary>
    public Func<string, IReadOnlyList<(string A, string B, double Metres, double Factor)>>? ExtraEdges { get; set; }

    private void ApplyLayout()
    {
        if (!stored.ArrangeByDistance || !stored.Enabled || service.MyId is not { } me)
        {
            if (layoutPlaces.Count > 0) PublishLayout(new Dictionary<SuperDropId, SuperDropPlacement>());
            return;
        }
        lastLayout = Now;
        layouts++;
        var meText = me.Text;
        var pairs = new Dictionary<SuperDropPairKey, double>();
        foreach (var (key, d) in ranges.Pairs(meText)) pairs[key] = d;
        var onMap = service.Peers.Select(p => p.Id.Text).ToHashSet();
        var scales = new Dictionary<SuperDropPairKey, double>();
        if (ExtraEdges?.Invoke(meText) is { } edges)
            foreach (var edge in edges)
            {
                var key = new SuperDropPairKey(edge.A, edge.B);
                if (pairs.ContainsKey(key)) continue;
                pairs[key] = edge.Metres;
                if (edge.Factor < 1) scales[key] = edge.Factor;
            }
        var ids = new HashSet<string>();
        foreach (var key in pairs.Keys)
            foreach (var x in new[] { key.A, key.B })
                if (x != meText && (onMap.Contains(x) || x.StartsWith("tok:", StringComparison.Ordinal))) ids.Add(x);
        var anchors = new Dictionary<string, double>();
        foreach (var text in stored.AnchorList)
            if (service.Peers.FirstOrDefault(p => p.Id.Text == text) is { Placement: { } place }) anchors[text] = place.Angle;
        var wanted = SuperDropLayout.Arrange(meText, ids.Order().ToList(), pairs, shown, anchors, scales);
        var next = SuperDropLayout.Threshold(shown, wanted);
        foreach (var (id, point) in next)
        {
            if (shown.TryGetValue(id, out var before) && before == point) continue;
            layoutMoves++;
            var from = shown.TryGetValue(id, out var was) ? $"({was.X:0.0},{was.Y:0.0})" : "new";
            moveLog.Add($"{id[..Math.Min(4, id.Length)]} {from}->({point.X:0.0},{point.Y:0.0})");
            if (moveLog.Count > 12) moveLog.RemoveAt(0);
        }
        shown.Clear();
        foreach (var (id, point) in next) shown[id] = point;
        // one place per computer: only a computer whose point moved (past the threshold) or that is new is settled again, so nothing trembles
        var geometry = service.Geometry;
        var taken = service.Peers.Where(p => p.Placement is not null).Select(p => geometry.Point(p.Placement!.Value)).ToList();
        var places = new Dictionary<SuperDropId, SuperDropPlacement>();
        var settled = new Dictionary<string, (SuperDropMetrePoint, SuperDropPlacement)>();
        foreach (var id in next.Keys.Order())
        {
            if (ParseId(id) is not { } parsed) continue;
            var point = next[id];
            SuperDropPlacement place;
            if (settledPlaces.TryGetValue(id, out var before) && before.Metres == point) place = before.Place;
            else
            {
                var raw = SuperDropLayout.Place(point);
                place = service.Peers.FirstOrDefault(p => p.Id == parsed)?.Placement ?? geometry.Settle(new SuperDropPlacement(raw.Angle, raw.Distance), taken);
            }
            settled[id] = (point, place);
            taken.Add(geometry.Point(place));
            places[parsed] = place;
        }
        settledPlaces.Clear();
        foreach (var (id, v) in settled) settledPlaces[id] = v;
        if (!places.OrderBy(p => p.Key.Text).SequenceEqual(layoutPlaces.OrderBy(p => p.Key.Text))) PublishLayout(places);
    }

    /// <summary>The person placed a computer by hand: with arranging on, the first two become the anchors that turn the layout (§20.8).</summary>
    private void HandPlaced(SuperDropId id)
    {
        if (!stored.ArrangeByDistance) return;
        if (stored.AnchorList.Count >= 2 || stored.AnchorList.Contains(id.Text)) { dirty = true; lastLayout = 0; return; }
        stored = stored with { Anchors = [.. stored.AnchorList, id.Text] };
        Save();
        shown.Clear();
        settledPlaces.Clear();
        dirty = true;
        lastLayout = 0;
        ApplyLayout();
    }

    private void ResetAnchors()
    {
        if (stored.AnchorList.Count == 0) return;
        stored = stored with { Anchors = [] };
        Save();
    }

    public string? DistanceWords(SuperDropId id)
    {
        if (!stored.Enabled || !distances.TryGetValue(id, out var d)) return null;
        var metres = Math.Max(1, (int)Math.Round(d));
        return metres == 1 ? "about 1 metre away" : $"about {metres} metres away";
    }

    // ---- signal lines (§20.4)

    private void PullIfDue(double t)
    {
        if (service.MyId is null || !service.Started || mapVisible == 0 || service.Identity is null) return;
        var e = Epoch;
        var trust = service.Trust.Book();
        foreach (var peer in service.Peers.ToList())
        {
            var id = peer.Id.Text;
            if (peer.Offline || service.EndpointsOf(peer.Id).Count == 0 || inFlight.Contains(id)) continue;
            if (t - lastPull.GetValueOrDefault(id) < 20) continue;
            var trusted = trust.IsTrusted(peer.Id);
            if (!SuperDropVisibilityGate.Allows(service.Visibility, peer.Id, trust) && !trusted) continue;
            var due = false;
            if (handOvers.TryGetValue(id, out var times) && times.Count > 0 && t >= times[0]) { times.RemoveAt(0); due = true; }
            if (!lastEpochPull.TryGetValue(id, out var last) || last != e) due = true;
            if (unresolvedAt > 0 && t - unresolvedAt < 5 && t - lastPull.GetValueOrDefault(id) >= (told.ContainsKey(id) ? 60 : 20)) due = true;
            if (trusted && t - lastNear.GetValueOrDefault(id) >= 30) due = true;
            if (due) Pull(peer, e, t);
        }
    }

    private void Pull(SuperDropPeerView peer, ulong e, double t)
    {
        var id = peer.Id.Text;
        if (service.Identity is not { } identity || service.EndpointsOf(peer.Id).FirstOrDefault() is not { } endpoint) return;
        var trust = service.Trust.Book();
        var signal = HelloFor(peer.Id) ?? new SuperDropHelloSignal();
        var near = trust.IsTrusted(peer.Id) ? new SuperDropMessage.Near(Epoch, NearEntries(id)) : null;
        lastPull[id] = t;
        lastEpochPull[id] = e;
        lastNear[id] = t;
        signalLinesOpened++;
        if (near is not null) nearsSent++;
        if (signal.Key is not null) keysHandedOver++;
        inFlight.Add(id);
        var name = service.MyName;
        var peerId = peer.Id;
        _ = Task.Run(async () =>
        {
            var outcome = await SuperDropSignalLines.PullAsync(identity, endpoint, peerId, name, "windows", signal, near,
                s => queue.TryEnqueue(() => PeerSignal(peerId, s)), n => queue.TryEnqueue(() => NearArrived(peerId, n.Entries)), CancellationToken.None, k => queue.TryEnqueue(() => NoteKey(peerId, k))).ConfigureAwait(false);
            queue.TryEnqueue(() => { inFlight.Remove(id); if (outcome == SuperDropSignalOutcome.Done) signalLinesAnswered++; });
        });
    }

    /// <summary>Right after a pairing both sides hand S over (§20.3.5): twice, because the other side may not have written its trust yet.</summary>
    public void PairingFinished(SuperDropId id)
    {
        if (!stored.Enabled) return;
        var t = Now;
        handOvers[id.Text] = [t + 0.5, t + 4];
        lastPull[id.Text] = 0;
    }

    private List<SuperDropNearEntry> NearEntries(string peer)
    {
        Dictionary<string, NearInfo> copy;
        lock (snapshotGate) copy = new(snapshot.Near);
        var list = new List<SuperDropNearEntry>();
        foreach (var (id, info) in copy.OrderBy(p => p.Key, StringComparer.Ordinal))
        {
            if (id != peer && !info.Everyone) continue;
            if (list.Count >= SuperDropNearEntry.MaxEntries) break;
            list.Add(new SuperDropNearEntry(id, Math.Min(40, Math.Max(0.1, info.Metres)), Math.Min(65535, Math.Max(1, info.Samples))));
        }
        return list;
    }

    /// <summary>What this PC's hello says to <paramref name="peer"/> about Bluetooth (§20.3.5, §20.4.1): its key only to a computer it trusts, its tokens only to one that may see it.</summary>
    public SuperDropHelloSignal? HelloFor(SuperDropId peer)
    {
        bool enabled, advertising;
        byte[]? ownKey;
        ulong epoch;
        IReadOnlyList<string> tokens;
        SuperDropVisibility mode;
        lock (snapshotGate) { enabled = snapshot.Enabled; advertising = snapshot.Advertising; ownKey = snapshot.OwnKey; epoch = snapshot.Epoch; tokens = snapshot.Tokens; mode = snapshot.Mode; }
        if (!enabled) return null;
        var trust = service.Trust.Book();
        byte[]? key = null;
        ulong? sentEpoch = null;
        IReadOnlyList<string>? sentTokens = null;
        if (SuperDropSignalHandOver.MaySendKey(trust.IsTrusted(peer) && !trust.IsBlocked(peer), mode == SuperDropVisibility.Nobody) && ownKey is not null) key = ownKey;
        if (advertising && tokens.Count == 2 && !trust.IsBlocked(peer) && SuperDropVisibilityGate.Allows(mode, peer, trust)) { sentEpoch = epoch; sentTokens = tokens; }
        var signal = new SuperDropHelloSignal(false, key, sentEpoch, sentTokens);
        return signal.IsEmpty ? null : signal;
    }

    /// <summary>The other computer's hello told something (on the UI thread): its key if this PC trusts it (§20.3.5), its tokens (§20.4.1).</summary>
    public void PeerSignal(SuperDropId peer, SuperDropHelloSignal signal)
    {
        if (!stored.Enabled) return;
        var trust = service.Trust.Book();
        if (signal.Key is { } key && SuperDropSignalHandOver.MayStoreKey(trust.IsTrusted(peer) && !trust.IsBlocked(peer)))
        {
            signalStore.SetHeld(peer.Text, key);
            keysStored++;
            foreach (var stale in resolved.Where(p => p.Value.Id is null).Select(p => p.Key).ToList()) resolved.Remove(stale);
            KeyHeld?.Invoke(peer);
        }
        if (signal.Epoch is { } e && signal.Tokens is { Count: 2 } tokens && !trust.IsBlocked(peer) && (told.Count < 400 || told.ContainsKey(peer.Text)))
        {
            told[peer.Text] = (e, tokens);
            foreach (var stale in resolved.Where(p => p.Value.Id is null).Select(p => p.Key).ToList()) resolved.Remove(stale);
        }
    }

    /// <summary>A key was stored for a computer: the far computers may resolve now.</summary>
    public event Action<SuperDropId>? KeyHeld;

    /// <summary>A <c>near</c> of a trusted computer (§20.4.3): its entries are used for the pairs "that computer ↔ the computer named".</summary>
    public void NearArrived(SuperDropId peer, IReadOnlyList<SuperDropNearEntry> entries)
    {
        if (!stored.Enabled || !service.Trust.Book().IsTrusted(peer) || service.MyId is not { } me) return;
        nearsReceived++;
        var onMap = service.Peers.Select(p => p.Id.Text).ToHashSet();
        foreach (var entry in entries)
            if (entry.Id == me.Text || onMap.Contains(entry.Id)) ranges.Tell(peer.Text, entry.Id, entry.Metres, entry.Samples);
        dirty = true;
    }

    // ISuperDropSignalHost (any thread)

    SuperDropSignalAdmission ISuperDropSignalHost.Admit(SuperDropId peer)
    {
        var trust = service.Trust.Book();
        if (trust.IsBlocked(peer)) return SuperDropSignalAdmission.Busy;
        lock (snapshotGate)
        {
            if (!snapshot.Enabled || !SuperDropVisibilityGate.Allows(snapshot.Mode, peer, trust)) return SuperDropSignalAdmission.Busy;
            var t = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
            snapshot.LineStarts = snapshot.LineStarts.Where(x => t - x < SuperDropSignalLines.Seconds.TotalSeconds).ToList();
            if (snapshot.LineStarts.Count >= 4) return SuperDropSignalAdmission.Busy;
            if (snapshot.LastLineFrom.TryGetValue(peer.Text, out var last) && t - last < 20) return SuperDropSignalAdmission.Busy;
            if (snapshot.LastLineFrom.Count > 500) snapshot.LastLineFrom = snapshot.LastLineFrom.Where(p => t - p.Value < 20).ToDictionary(p => p.Key, p => p.Value);
            snapshot.LineStarts.Add(t);
            snapshot.LastLineFrom[peer.Text] = t;
        }
        return SuperDropSignalAdmission.Show;
    }

    SuperDropHelloSignal? ISuperDropSignalHost.HelloFor(SuperDropId peer) => HelloFor(peer);

    private void NoteKey(SuperDropId peer, byte[] key)
    {
        if (!service.Trust.Book().IsTrusted(peer) || service.Trust.Book().TrustedEntry(peer)?.Key is not null) return;
        service.Trust.Update(book => { if (book.IsTrusted(peer) && !book.IsBlocked(peer)) book.NoteKey(peer, key); });
    }

    void ISuperDropSignalHost.PeerKey(SuperDropId peer, byte[] key) => queue.TryEnqueue(() => NoteKey(peer, key));

    void ISuperDropSignalHost.PeerSignal(SuperDropId peer, SuperDropHelloSignal signal) => queue.TryEnqueue(() => PeerSignal(peer, signal));

    SuperDropMessage.Near? ISuperDropSignalHost.NearAnswer(SuperDropId peer, SuperDropMessage.Near received)
    {
        var book = service.Trust.Book();
        bool on;
        lock (snapshotGate) on = snapshot.Enabled;
        if (!on || !book.IsTrusted(peer) || book.IsBlocked(peer)) return null;
        queue.TryEnqueue(() => { signalLinesAnswered++; NearArrived(peer, received.Entries); });
        return new SuperDropMessage.Near(Epoch, NearEntries(peer.Text));
    }

    // ---- trust changed (§20.3.6)

    private void OnServiceChanged()
    {
        var book = service.Trust.Book();
        var trustedNow = book.Trusted.Select(t => t.Id.Text).ToHashSet();
        var heldBlocked = book.Blocked.Any(b => signalStore.Held().ContainsKey(b.Id.Text));
        if (!trustedNow.SetEquals(knownTrusted) || heldBlocked) TrustChanged(book, trustedNow);
        else { Reconcile(); }
        Posted();
    }

    private void TrustChanged(SuperDropTrustBook book, HashSet<string> trustedNow)
    {
        var fresh = trustedNow.Except(knownTrusted).ToList();
        var removed = knownTrusted.Except(trustedNow).Any();
        knownTrusted = trustedNow;
        var lost = false;
        foreach (var id in signalStore.Held().Keys.ToList())
        {
            if (trustedNow.Contains(id) && !(ParseId(id) is { } p && book.IsBlocked(p))) continue;
            signalStore.Forget(id);
            lost = true;
            foreach (var key in resolved.Where(r => r.Value.Id == id).Select(r => r.Key).ToList()) resolved.Remove(key);
            lastHeard.Remove(id);
            ranges.Forget(id);
        }
        if (stored.Enabled || signalStore.OwnIfAny() is not null)
        {
            if ((removed || lost) && signalStore.OwnIfAny() is not null)
            {
                signalStore.RotateOwn();   // the old S resolves nothing of this PC's next advertisements
                withdrawals++;
                var t = Now;
                foreach (var id in trustedNow) { handOvers[id] = [t + 0.2]; lastPull[id] = 0; }
                Reconcile();
            }
            foreach (var id in fresh) if (ParseId(id) is { } parsed) PairingFinished(parsed);
        }
        dirty = true;
    }

    // ---- the notices of the map

    private void Posted()
    {
        if (posting) return;
        posting = true;
        try { PostedNow(); } finally { posting = false; }
    }

    private void PostedNow()
    {
        void Set(string id, int order, string text, string glyph, bool on, IReadOnlyList<SuperDropNoticeButton> buttons, Action? dismiss)
        {
            if (!on) { SuperDropSeams.Withdraw(id); return; }
            if (SuperDropSeams.PostedNotices.Any(n => n.Id == id && n.Text == text)) return;
            SuperDropSeams.Post(new SuperDropNotice(id, order, text, glyph) { Buttons = buttons, Dismiss = dismiss });
        }
        Set("superdrop.bluetooth-line", 30, "Arrange the map by distance: Bluetooth can tell which computers are near. It only listens while this map is open.", "\uE702", BluetoothOfferShown,
            [new SuperDropNoticeButton("superdrop.bluetooth-line.turn-on", "Turn on Bluetooth", () => SetEnabled(true))], DismissOffer);
        Set("superdrop.arrange-offer", 31, "Three or more computers are near. Arrange the map by how far away they are?", "\uE702", ArrangeOfferShown,
            [new SuperDropNoticeButton("superdrop.arrange-offer.turn-on", "Arrange by distance", () => SetArrangeByDistance(true))], DismissArrangeOffer);
        Set("superdrop.bluetooth-problem", 8, ProblemText ?? "", "\uE783", ProblemText is not null && mapVisible > 0,
            ProblemIsPermission ? [new SuperDropNoticeButton("superdrop.bluetooth-problem.open-settings", "Open Windows Settings", OpenPrivacySettings)] : [], null);
    }

    public void Refresh() { Reconcile(); Posted(); }

    // ---- test state

    public object TestState()
    {
        var places = layoutPlaces.ToDictionary(p => p.Key.Text, p => (object)new { angle = Math.Round(p.Value.Angle, 4), distance = Math.Round(p.Value.Distance, 3) });
        var known = distances.OrderBy(p => p.Key.Text).Select(p => new { id = p.Key.Text, shortId = p.Key.Short, metres = Math.Round(p.Value, 2), words = DistanceWords(p.Key) ?? "" }).ToList();
        var rangesState = ranges.Heard.ToDictionary(p => p.Key, p => (object)new { samples = p.Value.Samples, known = p.Value.Known });
        return new
        {
            enabled = stored.Enabled, arrange = stored.ArrangeByDistance, objectsCreated = counters.ObjectsCreated, advertisementsStarted = counters.AdvertisementsStarted,
            scansStarted = counters.ScansStarted, radio = radioState.ToString().ToLowerInvariant(), advertising = advertisedHex is not null, advertisedHex = advertisedHex ?? "",
            advertisedEpoch = advertisedEpoch is { } ae ? (long)ae : -1, listening, mapVisible, epoch = (long)Epoch, clockOffset, known, ranges = rangesState,
            strangers, heardTrusted = heardTrusted.Select(i => i.Text).Order().ToList(), seen, offerShown = ArrangeOfferShown, bluetoothOfferShown = BluetoothOfferShown,
            offerDismissed = stored.OfferDismissed, anchors = stored.AnchorList, layoutPlaces = places, layouts, layoutMoves, moveLog = moveLog.ToList(),
            held = signalStore.Held().Keys.Order().ToList(), hasOwnKey = signalStore.OwnIfAny() is not null, told = told.Keys.Order().ToList(), signalLinesOpened, signalLinesAnswered,
            nearsReceived, nearsSent, keysHandedOver, keysStored, withdrawals, linkSupported = radio is not null, linksOpened, privacyOpened = privacyOpened ?? "",
            problem = ProblemText ?? "", canAdvertise = CanAdvertise, listenOnly = ListenOnlyText ?? "", peers = service.Peers.Count,
        };
    }
}
