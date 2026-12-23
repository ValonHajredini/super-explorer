using System.Net;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>One computer on the map, with every word and fact the views and the test state need. Made by the service; never changed.</summary>
public sealed record SuperDropPeerView(
    SuperDropId Id, string Name, SuperDropHello Hello, int Slot, SuperDropPlacement? Placement, SuperDropRoadKind? Road, bool Trusted, bool Blocked,
    string? LookalikeOf, SuperDropIncompatibility? Incompatible, DateTimeOffset? LastSeen, string? LastSeenText, bool AddedByAddress, bool AnotherNetwork,
    string? ReachedThrough, string Subtitle, string Label, bool CanSend, string? WhyNot, SuperDropPlacement? LayoutPlace = null, string? DistanceWords = null)
{
    public bool Offline => LastSeen is not null && ReachedThrough is null;
    public string Short => Id.Short;
}

/// <summary>
/// Super Drop for the whole app (one per app): who this PC is, who is on the network, who may see this PC, and where the map's places are kept.
/// <b>Nothing starts before the person opens Super Drop</b> — no key, no listener, no announcement, no Windows question — and from then on it
/// starts at every launch (<see cref="StartIfUsed"/>). Every member is for the UI thread; transports and probes are marshalled onto it.
/// <para>The coming sessions / send lane asks this class: <see cref="Peers"/>, <see cref="EndpointsOf"/>, <see cref="Admitter"/>, <see cref="Trust"/>,
/// <see cref="ReceiveResolution"/>, <see cref="Identity"/>, <see cref="Changed"/>.</para>
/// </summary>
public sealed partial class SuperDropService
{
    private static readonly ConditionalWeakTable<AppServices, SuperDropService> Services = [];

    public static SuperDropService For(AppServices services) => Services.GetValue(services, s => new SuperDropService(s));

    /// <summary>The send lane's listener: the engine of <see cref="SuperDropExchanges"/> (asked once the identity is open, so it can read it).</summary>
    public static Func<SuperDropService, ISuperDropListenerHost?>? HostFactory { get; set; }

    private readonly AppServices services;
    private readonly DispatcherQueue queue;
    private readonly SuperDropSettingsFiles files;
    private readonly bool e2e;
    private readonly Dictionary<SuperDropId, SuperDropHello> announced = [];
    private readonly Dictionary<SuperDropId, SuperDropHello> lastKnown = [];
    private readonly SuperDropServiceBook serviceBook = new();
    private readonly SuperDropPendingTracker pending = new();
    private readonly HashSet<SuperDropId> hiddenSeen = [];
    private SuperDropPeerBook? book;
    private SuperDropArrangementBook arrangement = new();
    private SuperDropSettings settings;
    private ISuperDropTransport? transport;
    private ISuperDropListenerHost? host;
    private ISuperDropNetworks? networks;
    private DispatcherQueueTimer? tick;
    private bool started, listening, settled;
    private DateTimeOffset startedAt;
    private byte[]? lastTxt;
    private SuperDropVisibility? unknownChoice;
    // until the first read of the networks is in the state is "pending": hidden, no question yet
    private SuperDropVisibilityState visibilityStateValue = new(SuperDropVisibility.Nobody, false, IsPending: true);
    private readonly object visibilityStateLock = new();
    /// <summary>A struct of several fields, read by the engine's threads: always read and written whole, under a lock.</summary>
    private SuperDropVisibilityState visibilityState
    {
        get { lock (visibilityStateLock) return visibilityStateValue; }
        set { lock (visibilityStateLock) visibilityStateValue = value; }
    }
    private IReadOnlyList<SuperDropWindowsLink>? lastLinks;
    private IReadOnlyList<string> lastAddresses = [];
    private bool readRunning, readAgain, readAgainAnnounce, retryListen;
    private List<Action> readThens = [], readQueuedThens = [];
    private readonly object visibilityLock = new();
    private volatile IReadOnlyList<SuperDropPeerView> views = [];

    private SuperDropService(AppServices services)
    {
        this.services = services;
        queue = DispatcherQueue.GetForCurrentThread() ?? throw new InvalidOperationException("Super Drop starts on the UI thread.");
        e2e = services.Environment.IsE2E;
        files = new SuperDropSettingsFiles(services.Environment.UserData);
        settings = SuperDropSettings.FromJson(files.Read(SuperDropSettings.Name));
        Trust = new SuperDropTrustStore(files);
        VisibilityStore = new SuperDropVisibilityStore(files);
        ReceiveStore = new SuperDropReceiveStore(files);
        Clock = () => DateTimeOffset.UtcNow;
        Admitter = new SuperDropAdmitter(Trust, () => Clock(), () => VisibilityState.Mode);
        Profile = SuperDropProfile.FromJson(files.Read("superdrop-me"));
        ViewsChanged += () => { };
    }

    // ---- what the others (the send lane, the tests) ask

    public AppServices AppServices => services;
    public Func<DateTimeOffset> Clock { get; set; }
    public SuperDropTrustStore Trust { get; }
    public SuperDropVisibilityStore VisibilityStore { get; }
    public SuperDropReceiveStore ReceiveStore { get; }
    public SuperDropAdmitter Admitter { get; }
    public SuperDropProfile Profile { get; private set; }
    public SuperDropSettings Settings => settings;
    /// <summary>Has the person ever opened Super Drop (or does a launch start it)? Until then nothing is made, listened on or announced.</summary>
    public bool IsInUse => settings.Used;
    public bool Started => started;
    /// <summary>This PC's key, once started; null before it and when it could not be opened (<see cref="Problem"/>).</summary>
    public SuperDropIdentity? Identity { get; private set; }
    public SuperDropId? MyId => Identity?.Id;
    public string MyName { get; private set; } = "";
    public SuperDropHello? MyHello { get; private set; }
    public SuperDropVisibilityState VisibilityState => visibilityState;
    public SuperDropVisibility Visibility => visibilityState.Mode;
    public string? Problem { get; private set; }
    /// <summary>What the transport says is wrong with finding or announcing, in words; null when nothing is.</summary>
    public string? TransportProblem => transport?.Status.Problem;
    /// <summary>The key could not be opened and nothing was made over it: the map offers "Make a new identity" (brief, item 7).</summary>
    public bool IdentityNeedsRepair { get; private set; }
    public bool IdentityCreated { get; private set; }
    public string KeyStoreName { get; private set; } = "";
    public int Port => host?.Port ?? 0;
    public bool Announcing => transport?.Status.Announcing ?? false;
    public bool Browsing => transport?.Status.Browsing ?? false;
    public string TransportName => transport?.GetType().Name ?? "none";
    public int HiddenByMode { get; private set; }
    public int Changes { get; private set; }
    public int Reannounces { get; private set; }
    public int NetworkReads { get; private set; }
    public int Resets { get; private set; }
    public IReadOnlyList<SuperDropPeerView> Peers => views;
    public SuperDropPeerView? Peer(SuperDropId id) => views.FirstOrDefault(p => p.Id == id);
    /// <summary>The first computer a person selected on the map (the commands act on it).</summary>
    public SuperDropId? Selected { get; set; }
    /// <summary>True until the person pressed Continue on the sentence about Windows' firewall question (first real listen only).</summary>
    public bool WaitingForFirewallSentence => started && !listening && host is { WillAskFirewall: true } && !settings.Listened && Identity is not null && firewall is { SentenceNeeded: true };
    public bool Listening => listening;
    public string NetworksText => networks?.Describe() ?? "";

    public event Action? Changed;
    /// <summary>The peers' places or words changed (the map redraws).</summary>
    public event Action ViewsChanged;

    /// <summary>The live ways to reach a computer: where its services answer, best road first. Empty = not on the network now (§15.1).</summary>
    /// <summary>Where a computer can be reached (read by the engine's threads): a copy, from a table that is replaced whole under one lock, never changed in place.</summary>
    public IReadOnlyList<SuperDropEndpoint> EndpointsOf(SuperDropId id)
    {
        Dictionary<SuperDropId, List<SuperDropEndpoint>> table;
        lock (endpointsLock) table = endpoints;
        return table.TryGetValue(id, out var found) ? found.OrderBy(e => e.Road).ToList() : [];
    }
    private readonly object endpointsLock = new();
    private readonly Dictionary<string, IReadOnlyList<SuperDropEndpoint>> serviceEndpoints = new(StringComparer.Ordinal);
    private Dictionary<SuperDropId, List<SuperDropEndpoint>> endpoints = [];
    private readonly Dictionary<string, SuperDropId> serviceOwner = new(StringComparer.Ordinal);

    /// <summary>Where received files go right now (§16.6): the chosen folder, else Downloads (the folder under <c>SE_HOME</c> under e2e).</summary>
    public SuperDropReceiveResolution ReceiveResolution
    {
        get
        {
            // the check touches the disk (a test file is written): the UI thread gets the last answer, and a fresh one is asked for off it
            lock (receiveLock)
            {
                if (receiveCache is { } cached && DateTime.UtcNow - receiveCachedAt < TimeSpan.FromSeconds(5)) return cached;
                if (!receiveReading)
                {
                    receiveReading = true;
                    _ = Task.Run(() =>
                    {
                        SuperDropReceiveResolution? old;
                        lock (receiveLock) old = receiveCache;
                        var fresh = ReceiveResolutionFresh;
                        lock (receiveLock) receiveReading = false;
                        if (!Equals(old, fresh)) queue.TryEnqueue(Raise);
                    });
                }
                return receiveCache ?? ReceiveStore.Resolve(DownloadsFolder, _ => null); // before the first check: the choice as made, no disk touched
            }
        }
    }

    private readonly object receiveLock = new();
    private SuperDropReceiveResolution? receiveCache;
    private DateTime receiveCachedAt;
    private bool receiveReading;

    /// <summary>The check itself, on the disk: for a thread that is not the UI thread (a transfer about to write).</summary>
    public SuperDropReceiveResolution ReceiveResolutionFresh
    {
        get
        {
            var fresh = ReceiveStore.Resolve(DownloadsFolder, ProblemOfFolder);
            lock (receiveLock) { receiveCache = fresh; receiveCachedAt = DateTime.UtcNow; }
            return fresh;
        }
    }

    private string? downloads;
    public string DownloadsFolder => downloads ??= services.Environment.HomeIsOverridden
        ? Path.Combine(services.Environment.Home, "Downloads")
        : Windows.Storage.UserDataPaths.GetDefault().Downloads;

    private static SuperDropReceiveProblem? ProblemOfFolder(string path)
    {
        if (File.Exists(path)) return SuperDropReceiveProblem.NotAFolder;
        if (!Directory.Exists(path)) return SuperDropReceiveProblem.Missing;
        try
        {
            var probe = Path.Combine(path, ".se-write-test-" + Guid.NewGuid().ToString("N"));
            File.WriteAllBytes(probe, []);
            File.Delete(probe);
            return null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return SuperDropReceiveProblem.NotWritable; }
    }

    // ---- starting

    /// <summary>The person opened Super Drop: from now on it runs, at every launch too.</summary>
    public void Opened()
    {
        if (!settings.Used) SaveSettings(settings with { Used = true });
        Start();
    }

    /// <summary>A launch: starts only when Super Drop was opened before (a person who never did gets nothing).</summary>
    public void StartIfUsed()
    {
        if (settings.Used) Start();
    }

    private void Start()
    {
        if (started) return;
        started = true;
        startedAt = Clock();
        networks = e2e ? new SuperDropFakeNetworkSource(services.Environment.UserData, E2E("SE_SUPERDROP_NETWORK_ID"), int.TryParse(E2E("SE_SUPERDROP_NETWORK_DELAY_MS"), out var delay) ? delay : 0) : new SuperDropWindowsNetworks();
        if (e2e) Features.DetailsList.StallMonitor.Start(queue, services.Log); // the driver's count of how long the UI thread did not answer
        lastTickAt = DateTime.UtcNow;
        OpenIdentity();
        if (Identity is null) { Raise(); return; }
        arrangement = SuperDropArrangementBook.FromJson(files.Read("superdrop-arrangement"));
        book = new SuperDropPeerBook(Identity.Id) { Placements = arrangement.Placements };
        transport = MakeTransport();
        transport.Found += found => queue.TryEnqueue(() => OnFound(found));
        transport.Gone += name => queue.TryEnqueue(() => OnGone(name));
        transport.StatusChanged += _ => queue.TryEnqueue(Raise);
        transport.StartBrowsing();
        LoadHelperCache(); // what the login helper saw while the app was closed: drawn at once, before discovery has spoken (w_59)
        watcher = new SuperDropNetworkWatcher(() => queue.TryEnqueue(() => NetworkMoved(SuperDropNetworkChange.Network)), TimeSpan.FromMilliseconds(e2e ? 200 : 1000));
        tick = queue.CreateTimer();
        tick.Interval = TimeSpan.FromSeconds(e2e ? 1 : 5);
        tick.Tick += (_, _) => OnTick();
        tick.Start();
        // the listener waits for the first read of the networks (off the UI thread): "Nobody" may listen on any port, everyone else on 45871 first (§19.3)
        RefreshNetworks(announce: false, then: FinishStart);
    }

    private void FinishStart()
    {
        if (host is not null || !started) return;
        host = HostFactory?.Invoke(this);
        if (host is null && SuperDropComposition.PlaceholderListenerAllowed(e2e)) host = new SuperDropPlaceholderListener(loopbackOnly: true);
        if (host is null) { Problem = "Super Drop can’t listen for other computers in this build."; Raise(); return; }
        if (!host.WillAskFirewall) _ = ListenAsync();
        else _ = ReadFirewallThenListenAsync();
    }

    // ---- the firewall (§19.2): read once, off the UI thread; it changes nothing

    private SuperDropWindowsFirewall? firewall;

    /// <summary>What Windows Firewall says about this program (null until read, and always null under e2e, where the listener is loopback and Windows asks nothing).</summary>
    public SuperDropWindowsFirewall? Firewall => firewall;

    private async Task ReadFirewallThenListenAsync()
    {
        var facts = await Task.Run(() => SuperDropProbes.ReadFirewall(Environment.ProcessPath));
        firewall = SuperDropWindowsFirewall.From(facts);
        if (WaitingForFirewallSentence) Raise();
        else await ListenAsync();
    }

    private string? E2E(string name) => e2e ? Environment.GetEnvironmentVariable(name) : null;

    private ISuperDropTransport MakeTransport()
    {
        if (e2e) return SuperDropComposition.Transport(true, E2E("SE_SUPERDROP_NETWORK_DIR"));
        return SuperDropComposition.Transport(false, null);
    }

    private SuperDropDpapiFileKeyStore? keyStore;
    private ISuperDropHardwareIdentity? hardwareIdentity;

    private void OpenIdentity()
    {
        keyStore = new SuperDropDpapiFileKeyStore(services.Environment.UserData);
        KeyStoreName = keyStore.Name;
        hardwareIdentity = E2E("SE_SUPERDROP_HARDWARE_ID") is { Length: > 0 } fixedId ? new SuperDropFixedHardwareIdentity(fixedId) : new SuperDropWindowsHardwareIdentity();
        try
        {
            // §3.3: no key = make one; the same hardware = keep; another hardware = a clone, a new key; unreadable on the same hardware = off with a reason
            var opened = SuperDropIdentity.Open(keyStore, hardwareIdentity);
            Identity = opened.Identity;
            IdentityCreated = opened.Created;
            Problem = opened.Problem is null ? null : "Super Drop is off: this PC’s identity can’t be opened.";
            IdentityNeedsRepair = opened.Identity is null;
        }
        catch (SuperDropKeyStoreException)
        {
            Problem = "Super Drop is off: this PC’s identity can’t be opened.";
            IdentityNeedsRepair = true;
        }
    }

    /// <summary>"Make a new identity": the old file is kept aside, this PC becomes a new computer for everybody (its trust is lost with it).</summary>
    public void MakeNewIdentity()
    {
        if (!IdentityNeedsRepair || keyStore is null || hardwareIdentity is null) return;
        Identity = SuperDropIdentity.MakeNew(keyStore, hardwareIdentity);
        IdentityCreated = true;
        IdentityNeedsRepair = false;
        Problem = null;
        started = false;
        Start();
    }

    /// <summary>The listener could not start (a socket error): the map says so and the next network change tries again.</summary>
    public bool RetryingListen => retryListen;

    private async Task ListenAsync()
    {
        if (host is null || listening) return;
        try { await host.StartAsync(); }
        catch (Exception e) when (e is System.Net.Sockets.SocketException or IOException or InvalidOperationException or System.Security.Authentication.AuthenticationException or UnauthorizedAccessException or ObjectDisposedException)
        {
            // a socket error is a sentence on the map, and the next network change tries again (the listener may simply not have had a network yet)
            retryListen = true;
            Problem = "This PC can’t receive right now: " + e.Message + " Super Drop tries again when the network changes.";
            Raise();
            return;
        }
        retryListen = false;
        if (Problem is { } old && old.StartsWith("This PC can’t receive right now", StringComparison.Ordinal)) Problem = null;
        listening = true;
        if (!settings.Listened) SaveSettings(settings with { Listened = true });
        BuildMe();
        await Helper.SuperDropAppHandOver.WaitForQuietAsync(); // w_56: the login helper may still hold the network name
        await AnnounceAsync(force: true);
        Raise();
    }

    /// <summary>The person pressed Continue on the sentence about the firewall: now the first real listen happens.</summary>
    public void ContinueAfterFirewallSentence() => _ = ListenAsync();

    private void SaveSettings(SuperDropSettings next)
    {
        settings = next;
        files.Write(SuperDropSettings.Name, next.ToJson());
    }

    /// <summary>The page shown last (map or list) is remembered.</summary>
    public void SetPage(SuperDropPage page)
    {
        if (settings.Page == page) return;
        SaveSettings(settings with { Page = page });
        Raise();
    }

    // ---- me

    private void BuildMe()
    {
        if (Identity is null) return;
        var computer = E2E("SE_SUPERDROP_NAME") ?? Environment.MachineName;
        MyName = Profile.EffectiveName(computer, Identity.Id);
        var version = AppInfo.VersionOf(System.Reflection.Assembly.GetEntryAssembly() ?? typeof(SuperDropService).Assembly).Version;
        var wire = visibilityState.Mode.Wire() ?? SuperDropWireVisibility.Everyone;
        // a test makes an older or newer computer (§19.5): the protocol numbers it speaks, "2" or "1,2"
        var numbers = (E2E("SE_SUPERDROP_PROTOCOLS") ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Select(t => int.TryParse(t, out var n) && n > 0 ? n : 0).Where(n => n > 0).ToList();
        MyHello = numbers.Count == 0
            ? SuperDropHello.Create(Identity.Id, MyName, SuperDropOS.Windows, null, wire, Profile.Colour, version)
            : SuperDropHello.Create(Identity.Id, MyName, SuperDropOS.Windows, null, wire, Profile.Colour, version, oldestVersion: numbers.Min(), version: numbers.Max());
    }

    public IReadOnlyList<string> MyAddresses => e2e ? (Port > 0 ? ["127.0.0.1"] : []) : lastAddresses; // read with the networks, off the UI thread

    /// <summary>"192.168.1.20" (or with the port when it is not the default) for the line under this PC's name; null when it has no address.</summary>
    public string? MyAddressText => SuperDropLocalAddresses.Text(MyAddresses.ToList(), Port);

    // ---- announcing

    private async Task AnnounceAsync(bool force = false)
    {
        if (transport is null || Identity is null || !listening || host is null || host.Port == 0) return;
        BuildMe();
        var wire = visibilityState.Mode.Wire();
        try
        {
            if (wire is null)
            {
                if (transport.Status.Announcing) { await transport.WithdrawAsync(); Reannounces++; }
                lastTxt = null;
                return;
            }
            var txt = MyHello!.ToTxt();
            if (!force && lastTxt is not null && lastTxt.AsSpan().SequenceEqual(txt) && transport.Status.Announcing) return;
            lastTxt = txt;
            await transport.AnnounceAsync(Identity.Id, txt, host.Port);
            Reannounces++;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Problem = "Super Drop could not announce this PC.";
            services.Log.Write("superdrop: announce failed: " + e.Message);
        }
    }

    // ---- networks and visibility

    private SuperDropNetworkWatcher? watcher;

    /// <summary>The port a computer that shows itself listens on first (§19.3): 45871, or what a test says; null = any port ("Nobody").</summary>
    public int? WantedPort => e2e
        ? (int.TryParse(E2E("SE_SUPERDROP_DEFAULT_PORT"), out var testPort) && visibilityState.Mode != SuperDropVisibility.Nobody ? testPort : null)
        : SuperDropComposition.PreferredPort(visibilityState.Mode);

    private async Task MovePortIfDueAsync()
    {
        if (host is not ISuperDropPortMovable movable || !listening || WantedPort is not { } wanted || movable.Port == wanted) return;
        try
        {
            if (await movable.MoveToAsync(wanted)) await AnnounceAsync(force: true); // the announcement carries the port it listens on now
        }
        catch (Exception e) when (e is InvalidOperationException or ObjectDisposedException or System.Net.Sockets.SocketException) { }
    }
    private DateTime lastTickAt;

    /// <summary>Why the network was looked at again.</summary>
    public enum SuperDropNetworkChange { Network, Wake }

    /// <summary>
    /// The one hook for "the network changed, or the PC woke": the networks are read again, discovery looks again, this PC is announced again, and then this event
    /// is raised for whoever keeps lines open (the engine pauses or retries them). Raised on the UI thread.
    /// </summary>
    public event Action<SuperDropNetworkChange>? NetworkChanged;
    public int NetworkMoves { get; private set; }
    public int Wakes { get; private set; }

    internal void NetworkMoved(SuperDropNetworkChange reason)
    {
        if (!started) return;
        NetworkMoves++;
        if (reason == SuperDropNetworkChange.Wake) Wakes++;
        RefreshNetworks(announce: false, then: () => { if (listening) _ = AnnounceAsync(force: true); else if (retryListen) _ = ListenAsync(); }); // announced with what the new read says
        (transport as ISuperDropRefreshable)?.RefreshDiscovery();
        NetworkChanged?.Invoke(reason);
        Raise();
    }

    /// <summary>Test seam: the PC woke from sleep.</summary>
    public void PretendWake() => NetworkMoved(SuperDropNetworkChange.Wake);

    /// <summary>
    /// Reads the connections again and takes the answer to "who can see this PC here". The read (adapters, the Network List Manager, the gateway's hardware address,
    /// the visibility file) runs off the UI thread, one at a time; a request that comes while one runs is answered by one more read after it. Everything else
    /// uses the last answer. <paramref name="then"/> runs on the UI thread once a read that began after this call has been applied.
    /// </summary>
    public void RefreshNetworks(bool announce = true, Action? then = null)
    {
        if (networks is null) return;
        if (readRunning)
        {
            readAgain = true;
            readAgainAnnounce |= announce;
            if (then is not null) readQueuedThens.Add(then);
            return;
        }
        readRunning = true;
        NetworkReads++;
        if (then is not null) readThens.Add(then);
        var source = networks;
        var store = VisibilityStore;
        var clock = Clock;
        var wantsAddresses = !e2e;
        _ = Task.Run(() =>
        {
            try
            {
                var links = source.Read();
                var now = clock();
                SuperDropNetworkBook book;
                lock (visibilityLock) book = store.Update(b => { foreach (var l in links) b.Touch(l.Link.Fingerprint, now); });
                var addresses = wantsAddresses ? SuperDropAdapters.LanAddresses(SuperDropAdapters.Read()) : (IReadOnlyList<string>)[];
                return (Links: links, Book: book, Addresses: addresses);
            }
            catch (Exception e) when (e is not OutOfMemoryException) { return default((IReadOnlyList<SuperDropWindowsLink> Links, SuperDropNetworkBook Book, IReadOnlyList<string> Addresses)); }
        }).ContinueWith(task => queue.TryEnqueue(() => NetworksRead(task.IsCompletedSuccessfully ? task.Result : default, announce)), TaskScheduler.Default);
    }

    private void NetworksRead((IReadOnlyList<SuperDropWindowsLink> Links, SuperDropNetworkBook Book, IReadOnlyList<string> Addresses) result, bool announce)
    {
        readRunning = false;
        var thens = readThens;
        readThens = readQueuedThens;
        readQueuedThens = [];
        if (started && result.Links is not null)
        {
            lastAddresses = result.Addresses;
            if (ApplyLinks(result.Links, result.Book) && announce) _ = AnnounceAsync();
        }
        foreach (var then in thens) then();
        if (readAgain)
        {
            readAgain = false;
            var again = readAgainAnnounce;
            readAgainAnnounce = false;
            var next = readThens;
            readThens = [];
            RefreshNetworks(again);
            readThens.AddRange(next);
        }
    }

    /// <summary>The state from the connections and the person's choices (pure). True when it changed.</summary>
    private bool ApplyLinks(IReadOnlyList<SuperDropWindowsLink> links, SuperDropNetworkBook book)
    {
        lastLinks = links;
        var now = Clock();
        pending.Note(links.Any(l => l.Link.IsPending), now);
        var next = book.StateForWindows(links, unknownChoice, pending.Expired(now));
        var changed = next != visibilityState;
        visibilityState = next;
        if (changed)
        {
            Reconcile();
            Raise();
        }
        return changed;
    }

    /// <summary>The last read of the connections (empty until the first is in).</summary>
    internal IReadOnlyList<SuperDropWindowsLink> Links => lastLinks ?? [];

    /// <summary>The person's choice for the network(s) this PC is on (§16.5): remembered by fingerprint, for the session when the network cannot be told.</summary>
    public void SetVisibility(SuperDropVisibility mode)
    {
        if (lastLinks is not { } links) return; // nothing is known of the networks before the first read
        var now = Clock();
        var anyKnown = false;
        SuperDropNetworkBook book;
        lock (visibilityLock)
            book = VisibilityStore.Update(b =>
            {
                foreach (var link in links.Where(l => l.Link.Fingerprint is not null)) { b.Set(mode, link.Link.Fingerprint, now); anyKnown = true; }
            });
        if (!anyKnown || links.Any(l => l.Link.Fingerprint is null && !l.Link.IsPending)) unknownChoice = mode;
        ApplyLinks(links, book); // at once, from the last read
        RefreshNetworks(announce: false);
        Reconcile();
        _ = AnnounceAsync();
        Raise();
    }

    // ---- profile

    /// <summary>My own name and colour (§17.6): both are local; the hello carries them and is announced again within a second.</summary>
    public void SetProfile(string? name, string? colour)
    {
        Profile = new SuperDropProfile(string.IsNullOrWhiteSpace(name) ? null : name, colour);
        files.Write("superdrop-me", Profile.ToJson());
        _ = AnnounceAsync();
        Raise();
    }

    // ---- receive folder

    public void SetReceiveFolder(string? path)
    {
        ReceiveStore.Save(new SuperDropReceiveChoice(string.IsNullOrEmpty(path) ? null : path));
        _ = Task.Run(() =>
        {
            var resolution = ReceiveResolutionFresh;
            ReceiveStore.Save(SuperDropReceiveFolder.Noting(ReceiveStore.Choice(), resolution));
            queue.TryEnqueue(Raise);
        });
    }

    // ---- trust and block (the pairing itself is the trust lane's; these are what the lists in Settings and the menu do)

    public void StopTrusting(SuperDropId id) { ChangeTrust(b => b.StopTrusting(id)); TrustWithdrawn?.Invoke(id); }
    public void Block(SuperDropId id) { ChangeTrust(b => b.Block(id, Peer(id)?.Name ?? SuperDropName.Fallback(id), Clock())); TrustWithdrawn?.Invoke(id); }
    /// <summary>Stop trusting or block: whatever was held for the computer (its key, a pairing) is let go (the send lane).</summary>
    public event Action<SuperDropId>? TrustWithdrawn;
    public void Unblock(SuperDropId id) => ChangeTrust(b => b.Unblock(id));
    public void SetAcceptWithoutAsking(SuperDropId id, bool on) => ChangeTrust(b => b.SetAcceptWithoutAsking(id, on));

    /// <summary>The trust lane's way in: whatever it changes in the lists, the map follows.</summary>
    public void ChangeTrust(Action<SuperDropTrustBook> change)
    {
        Trust.Update(change);
        Reconcile();
        Raise();
    }

    // ---- the map's places (§17)

    public SuperDropArrangement Geometry { get; set; } = new();

    /// <summary>The place the map draws a computer at now, in points from this PC's disc.</summary>
    public SuperDropPoint PointOf(SuperDropPeerView peer, SuperDropArrangement geometry) =>
        (peer.Placement ?? peer.LayoutPlace) is { } place ? geometry.Point(place) : geometry.PointOfSlot(peer.Slot);

    /// <summary>A computer was put somewhere: it settles where it fits (never on another block), is remembered and stays.</summary>
    public SuperDropPlacement? Place(SuperDropId id, SuperDropPlacement wanted, SuperDropArrangement geometry)
    {
        if (book is null || Peer(id) is null) return null;
        var others = views.Where(p => p.Id != id).Select(p => PointOf(p, geometry)).ToList();
        var settled = geometry.Settle(wanted, others);
        arrangement.SetPlacement(settled, id, Clock());
        SaveArrangement();
        book.Placements = arrangement.Placements;
        Reconcile();
        Raise();
        HandPlaced?.Invoke(id);
        return settled;
    }

    /// <summary>Reset Arrangement (§17.1): nobody is hand-placed any more.</summary>
    public void ResetArrangement()
    {
        if (book is null) return;
        arrangement.ResetPlacements();
        SaveArrangement();
        book.ResetPlacements();
        Resets++;
        Reconcile();
        Raise();
        ArrangementReset?.Invoke();
    }

    public bool HasHandPlaced => arrangement.Entries.Any(e => e.Placement is not null);

    private void SaveArrangement() => files.Write("superdrop-arrangement", arrangement.ToJson());

    // ---- found by a typed address (§19.4): the send lane connects, the map shows the computer like any other, marked "Added by address"

    private readonly HashSet<SuperDropId> typed = [];

    /// <summary>A computer with a paused or no-contact transfer stays on the map, grey, until the transfer is over (set by the send lane).</summary>
    public Func<SuperDropId, bool>? KeepOnMap { get; set; }

    /// <summary>A computer reached by its address joins the map until the app stops (or it is announced for real).</summary>
    public void AddByAddress(SuperDropId id, string name, string os, IPEndPoint endpoint, int version = SuperDropHello.ProtocolVersion, int oldest = 1, string? appVersion = null)
    {
        if (book is null || Identity is null || id == Identity.Id) return;
        var hello = SuperDropHello.Create(id, name, new SuperDropOS(os), null, appVersion: appVersion, oldestVersion: oldest, version: version);
        var key = "typed:" + id.Text;
        var road = new SuperDropEndpoint(endpoint.Address, endpoint.Port, SuperDropRoadKind.Other);
        var (owner, previous) = serviceBook.Found(key, id, [new SuperDropRoad(road.Road)]);
        serviceEndpoints[key] = [road];
        serviceOwner[key] = owner;
        typed.Add(id);
        announced[id] = hello;
        lastKnown[id] = hello;
        if (previous is { } old) ForgetService(old);
        RebuildEndpoints();
        NoteSeen(hello, Clock());
        Reconcile();
        Raise();
    }

    public bool IsAddedByAddress(SuperDropId id) => typed.Contains(id) && !serviceEndpoints.Keys.Any(k => !k.StartsWith("typed:") && serviceOwner.TryGetValue(k, out var o) && o == id);

    // ---- finding

    private void OnFound(SuperDropFoundService found)
    {
        if (book is null || Identity is null) return;
        var reading = SuperDropHello.Decode(found.Txt);
        if (reading.Hello is not { } hello) return; // not a Super Drop computer (§2.3)
        if (hello.Id == Identity.Id) return;
        lock (cachedGate) cachedLive.Remove(hello.Id); // the network has spoken for this computer: it is live now
        var (id, previous) = serviceBook.Found(found.ServiceName, hello.Id, found.Endpoints.Select(e => new SuperDropRoad(e.Road)));
        serviceEndpoints[found.ServiceName] = found.Endpoints;
        serviceOwner[found.ServiceName] = id;
        announced[id] = hello;
        lastKnown[id] = hello;
        if (previous is { } old) ForgetService(old);
        RebuildEndpoints();
        NoteSeen(hello, Clock());
        Reconcile();
        Raise();
    }

    private void OnGone(string name)
    {
        if (book is null || serviceBook.Gone(name) is not { } gone) return;
        serviceEndpoints.Remove(name);
        serviceOwner.Remove(name);
        RebuildEndpoints();
        if (!gone.StillThere)
        {
            announced.Remove(gone.Id);
            hiddenSeen.Remove(gone.Id);
            if (lastKnown.TryGetValue(gone.Id, out var hello)) NoteSeen(hello, Clock(), force: true);
        }
        Reconcile();
        Raise();
    }

    private void ForgetService(SuperDropId id)
    {
        if (!serviceBook.Has(id)) announced.Remove(id);
    }

    private void RebuildEndpoints()
    {
        var next = new Dictionary<SuperDropId, List<SuperDropEndpoint>>();
        foreach (var (service, list) in serviceEndpoints)
        {
            if (!serviceOwner.TryGetValue(service, out var id)) continue;
            if (!next.TryGetValue(id, out var mine)) next[id] = mine = [];
            mine.AddRange(list);
        }
        lock (endpointsLock) endpoints = next; // the old table is never touched again: a thread that holds it reads a whole, older answer
    }

    private void NoteSeen(SuperDropHello hello, DateTimeOffset now, bool force = false)
    {
        var entry = arrangement.Entry(hello.Id);
        if (!force && entry is not null && now - entry.Seen < TimeSpan.FromHours(1) && entry.OS == hello.OS.Token && entry.Model == hello.Model) return;
        arrangement.NoteSeen(hello.Id, now, hello.OS.Token, hello.Model);
        SaveArrangement();
    }

    /// <summary>Makes the map what the announcements, the trust lists and the mode of the reader say it is: places stay, nothing jumps.</summary>
    private void Reconcile()
    {
        if (book is null) return;
        var trust = Trust.Book();
        var now = Clock();
        HiddenByMode = 0;
        ApplyHelperCache(trust);
        foreach (var (id, hello) in announced.ToList())
        {
            var shown = SuperDropReader.Shown(hello, trust);
            if (shown is null)
            {
                HiddenByMode++;
                book.Remove(id);
                continue;
            }
            book.Upsert(shown);
        }
        foreach (var id in book.Ordered.Select(p => p.Id).ToList())
        {
            if (announced.ContainsKey(id)) continue;
            if (KeepOnMap?.Invoke(id) == true && lastKnown.TryGetValue(id, out var waiting) && !trust.IsTrusted(id))
            {
                book.MarkOffline(waiting, arrangement.Entry(id)?.Seen ?? now);
                continue;
            }
            if (trust.TrustedEntry(id) is { } entry && lastKnown.TryGetValue(id, out var last) && settled)
                book.MarkOffline(last with { Name = entry.Name.Length == 0 ? last.Name : entry.Name }, arrangement.Entry(id)?.Seen ?? now);
            else if (trust.IsTrusted(id) && book.Peer(id) is { LastSeen: not null }) { }
            else if (!trust.IsTrusted(id)) book.Remove(id);
        }
        // a trusted computer the last run knew, not announcing now: it stays, grey, once the network has had its say
        if (settled)
            foreach (var entry in trust.Trusted)
            {
                if (announced.ContainsKey(entry.Id) || book.Contains(entry.Id) || entry.Id == Identity!.Id) continue;
                var seen = arrangement.Entry(entry.Id);
                if (seen is null || SuperDropOSOf(seen) is not { } os) continue;
                var name = entry.Name.Length == 0 ? SuperDropName.Fallback(entry.Id) : entry.Name;
                var hello = SuperDropHello.Create(entry.Id, name, os, seen.Model);
                lastKnown[entry.Id] = hello;
                book.MarkOffline(hello, seen.Seen);
            }
        NearReconcile(book, trust, now);
        MakeViews(trust, now);
    }

    private static SuperDropOS? SuperDropOSOf(SuperDropArrangementEntry entry) => entry.OS is { Length: > 0 } token ? new SuperDropOS(token) : null;

    private void MakeViews(SuperDropTrustBook trust, DateTimeOffset now)
    {
        if (book is null) return;
        var result = new List<SuperDropPeerView>();
        foreach (var peer in book.Ordered)
        {
            var hello = peer.Hello;
            var trusted = trust.IsTrusted(peer.Id);
            var blocked = trust.IsBlocked(peer.Id);
            var lookalike = trusted || blocked ? null : trust.Lookalike(peer.Id, hello.Name)?.Name;
            var verdict = SuperDropCompatibility.Decide([SuperDropHello.ProtocolVersion], hello.Version, hello.OldestVersion);
            var incompatible = verdict.Works ? null : new SuperDropIncompatibility(verdict, hello.AppVersion);
            SuperDropRoadKind? road = peer.IsOffline ? null : SuperDropRoads.Shown(serviceBook.RoadsOf(peer.Id));
            var lastSeenText = peer.LastSeen is { } seen && peer.ReachedThrough is null && !peer.AnotherNetwork ? SuperDropLastSeen.Text(seen, now) : null;
            string? whyNot = null;
            if (blocked) whyNot = SuperDropSendText.IsBlocked(hello.Name);
            else if (peer.ReachedThrough is not null && !SuperDropPassOnCenter.ExchangeAvailable) whyNot = SuperDropPassOnText.CannotReach(hello.Name);   // seen through another computer: a file goes over the network only
            else if (peer.ReachedThrough is not null) { }   // asked through the others (NB16); its answer decides the road
            else if (peer.IsOffline) whyNot = $"“{hello.Name}” is not on this network now.";
            else if (peer.AnotherNetwork) whyNot = $"“{hello.Name}” is on another network. Files can’t be sent until both computers are on the same network.";
            else if (incompatible is not null) whyNot = incompatible.Reason(hello.Name);
            var added = IsAddedByAddress(peer.Id);
            var subtitle = SuperDropMapText.Subtitle(hello, road, incompatible, added);
            var label = SuperDropMapText.NodeLabel(hello.Name, hello, road, trusted, blocked, lookalike, lastSeenText, peer.AnotherNetwork, incompatible, added, peer.ReachedThrough);
            var words = DistanceWords?.Invoke(peer.Id);
            if (words is not null) label += ", " + words;
            result.Add(new SuperDropPeerView(peer.Id, hello.Name, hello, peer.Slot, peer.Placement, road, trusted, blocked, lookalike, incompatible, peer.LastSeen,
                lastSeenText, added, peer.AnotherNetwork, peer.ReachedThrough, subtitle, label, whyNot is null, whyNot, peer.LayoutPlace, words));
        }
        views = result;
        if (Selected is { } selected && result.All(p => p.Id != selected)) Selected = null;
    }

    // ---- the helper's cache (w_59 · NB15, §22.5)

    private SuperDropHelperCache? helperCache;
    private readonly HashSet<SuperDropId> cachedLive = [];
    private readonly object cachedGate = new();
    /// <summary>How many computers were drawn from the cache before the network said so, and how many of those the network then confirmed (test state).</summary>
    public int CachedDrawn { get; private set; }
    public int CachedConfirmed { get; private set; }

    private static double UnixNow() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;

    private void LoadHelperCache()
    {
        try { helperCache = Helper.SuperDropReadyInBackground.ReadCache(services.Environment.UserData, UnixNow()); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { helperCache = null; }
        if (helperCache is { Entries.Count: > 0 }) Reconcile();
    }

    private void ApplyHelperCache(SuperDropTrustBook trust)
    {
        if (helperCache is null || Identity is null || book is null) return;
        var plan = SuperDropCachePlan.Make(helperCache, Identity.Id.Text, id => SuperDropId.TryParse(id, out var x) && trust.IsTrusted(x), id => SuperDropId.TryParse(id, out var x) && trust.IsBlocked(x), UnixNow(), discoveryConfirmed: settled);
        var live = new HashSet<SuperDropId>();
        foreach (var entry in plan.Live)
        {
            if (!SuperDropId.TryParse(entry.Id, out var id)) continue;
            live.Add(id);
            if (announced.ContainsKey(id)) continue;
            var hello = SuperDropHello.Create(id, entry.Name, new SuperDropOS(entry.Os), entry.Model, colour: entry.Colour);
            announced[id] = hello;
            lastKnown[id] = hello;
            lock (cachedGate) if (cachedLive.Add(id)) CachedDrawn++;
        }
        List<SuperDropId> dropped;
        lock (cachedGate) dropped = cachedLive.Where(id => !live.Contains(id)).ToList();
        foreach (var id in dropped)
        {
            lock (cachedGate) cachedLive.Remove(id);
            if (!serviceOwner.ContainsValue(id)) announced.Remove(id); // never heard from the network: it is only a cached drawing, and the cache no longer says it is here
        }
        foreach (var entry in plan.Grey)
        {
            if (!SuperDropId.TryParse(entry.Id, out var id) || announced.ContainsKey(id) || book.Contains(id)) continue;
            var hello = SuperDropHello.Create(id, entry.Name, new SuperDropOS(entry.Os), entry.Model, colour: entry.Colour);
            lastKnown[id] = hello;
            book.MarkOffline(hello, DateTimeOffset.FromUnixTimeMilliseconds((long)(entry.Seen * 1000)));
        }
    }

    /// <summary>Whether this computer is drawn only because the helper saw it (no announcement of its own has arrived yet).</summary>
    public bool IsCachedOnly(SuperDropId id) { lock (cachedGate) return cachedLive.Contains(id); }

    /// <summary>A send to a cached computer waits up to 8 s for discovery to find a live endpoint; it never sends to what the cache remembers (§22.5).</summary>
    internal async Task WaitForLiveEndpointAsync(SuperDropId id, CancellationToken cancel)
    {
        if (!IsCachedOnly(id)) return;
        var until = DateTime.UtcNow.AddSeconds(8);
        while (EndpointsOf(id).Count == 0 && DateTime.UtcNow < until && !cancel.IsCancellationRequested)
            await Task.Delay(200, cancel).ConfigureAwait(false);
    }

    // ---- time

    private int ticks;

    private void OnTick()
    {
        ticks++;
        _ = MovePortIfDueAsync(); // "at the next chance": a line that was open on the old port has ended by now, or the port was taken
        // a tick that comes much later than it should is a PC that slept: the network under it is not the one it knew
        var now = DateTime.UtcNow;
        var late = now - lastTickAt > TimeSpan.FromSeconds(e2e ? 15 : 20);
        lastTickAt = now;
        if (late) NetworkMoved(SuperDropNetworkChange.Wake);
        if (!settled && Clock() - startedAt >= TimeSpan.FromSeconds(e2e ? 2 : 4))
        {
            settled = true;
            Reconcile();
            Raise();
        }
        if (ticks % (e2e ? 3 : 1) == 0) RefreshNetworks(announce: true);
        if (ticks % (e2e ? 30 : 12) == 0 && views.Any(p => p.LastSeen is not null)) { MakeViews(Trust.Book(), Clock()); Raise(); } // "Last seen 2 minutes ago" moves on
    }

    /// <summary>The first look at what is on the network is over (the map may show the trusted computers that are away, grey).</summary>
    public bool Settled => settled;

    private void Raise()
    {
        Changes++;
        ViewsChanged?.Invoke();
        Changed?.Invoke();
    }

    /// <summary>Test seam: pretend the clock moved (the "Last seen" words, the settle).</summary>
    public void RefreshViews()
    {
        Reconcile();
        Raise();
    }

    public async Task StopAsync()
    {
        tick?.Stop();
        watcher?.Dispose();
        if (transport is not null) await transport.DisposeAsync();
        if (host is not null) await host.StopAsync();
        Identity?.Dispose();
        started = false;
    }
}
