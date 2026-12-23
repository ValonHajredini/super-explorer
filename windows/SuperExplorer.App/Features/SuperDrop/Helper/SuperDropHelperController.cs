using System.Diagnostics;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Helper;

namespace SuperExplorer.App.Features.SuperDrop.Helper;

/// <summary>What a toast / balloon of the helper looks like to a test: recorded under e2e, never shown.</summary>
internal sealed class SuperDropRecordingNotifier : ISuperDropNotifier
{
    public string Name => "recording";
    public List<string> Posted { get; } = [];
    public List<string> Removed { get; } = [];
    public List<string> Outcomes { get; } = [];
    public void Question(SuperDropIncoming incoming, string? code) { lock (Posted) Posted.Add(incoming.TransferId); }
    public void Remove(string transferId) { lock (Posted) Removed.Add(transferId); }
    public void Outcome(SuperDropIncoming incoming, string title, string detail, string? showPath) { lock (Posted) Outcomes.Add(title + " | " + detail); }
    public void Receiving(SuperDropIncoming incoming) { lock (Posted) Outcomes.Add("receiving " + incoming.TransferId); }
}

/// <summary>
/// The helper's whole life (w_56 · NB3b): the hand-over with the app (<see cref="SuperDropHandOverRules"/>), announcing and receiving through the same
/// <see cref="SuperDropEngine"/> as the app, the tray icon and its menu, the one switch. <b>It does nothing until the person's yes</b>: the app writes the Run value
/// only after "Turn on"; every look (twice a second, and at once on the app's signal) re-reads the switch, so "off" in Settings is felt within a second.
/// Everything the person decided is READ from the app's files (trust, visibility, name, receive folder, accept-without-asking); the helper only ever writes the
/// switch's <c>false</c>, its own history and its own ledger. It never makes an identity, never pairs, never sends.
/// </summary>
internal sealed partial class SuperDropHelperController
{
    public enum NetworkState { Stopped, Waiting, Announcing }

    private readonly AppEnvironment env;
    private readonly bool e2e;
    private readonly string userData;
    private readonly SuperDropJsonFiles files;
    private readonly SuperDropLocks locks;
    private readonly SuperDropLockFile appLock, announcingLock, helperLock;
    private readonly SuperDropTrayIcon tray;
    private readonly ISuperDropHelperRunValue run;
    private readonly string exe;
    private readonly string ownVersion;
    private readonly SuperDropTrustStore trust;
    private readonly SuperDropVisibilityStore visibilityStore;
    private readonly SuperDropReceiveStore receiveStore;
    private readonly SuperDropAdmitter admitter;
    private readonly SuperDropHistoryStore history;
    private readonly ISuperDropNetworks networks;
    private readonly SuperDropPendingTracker pending = new();
    private readonly object gate = new();
    private readonly List<SuperDropEngine> engines = [];
    private readonly HashSet<string> watching = [], notified = [], recorded = [];
    private readonly List<Dictionary<string, string>> opened = [];
    private readonly SuperDropStagingLedger ledger;
    private Thread? lookThread;
    private EventWaitHandle? signal;
    private volatile bool shuttingDown;
    private SuperDropHandOverRules.Role role = SuperDropHandOverRules.Role.Idle;
    private NetworkState network = NetworkState.Stopped;
    private string? problem;
    private SuperDropEngine? engine;
    private ISuperDropTransport? transport;
    private SuperDropIdentity? identity;
    private string name = "";
    private SuperDropProfile? announcedProfile;
    private SuperDropVisibility mode = SuperDropVisibility.Nobody;
    private SuperDropVisibility? announcedMode;
    private int looks, announcements;
    private DateTime lastBundleCheck = DateTime.MinValue;
    private bool buildIsCurrent = true, replacedByNewer, pretendUpdated, turnedOff, asleep;
    private DateTime? lastQuiet;
    /// <summary>One lock owns the transport, the engine and the lock files' state: the look thread, the tray's commands and the test pipe never change them at once.</summary>
    private readonly object stateGate = new();

    public SuperDropHelperController(AppEnvironment env, SuperDropTrayIcon tray, ISuperDropHelperRunValue run, string exePath)
    {
        this.env = env;
        e2e = env.IsE2E;
        userData = env.UserData;
        this.tray = tray;
        this.run = run;
        exe = exePath;
        files = new SuperDropJsonFiles(userData);
        locks = new SuperDropLocks(userData);
        appLock = locks.App();
        announcingLock = locks.Announcing();
        helperLock = locks.Helper();
        ownVersion = VersionOf(exe) ?? "";
        trust = new SuperDropTrustStore(files, readOnly: true);
        visibilityStore = new SuperDropVisibilityStore(files, readOnly: true);
        receiveStore = new SuperDropReceiveStore(files, readOnly: true);
        admitter = new SuperDropAdmitter(trust, () => DateTimeOffset.UtcNow, () => mode);
        history = new SuperDropHistoryStore(files, isApp: false);
        // its own working folders and its own ledger: two processes never write one JSON file
        EngineFolder = Path.Combine(userData, "superdrop", "helper-state");
        ledger = new SuperDropStagingLedger(EngineFolder);
        networks = e2e ? new SuperDropFakeNetworkSource(userData, Environment.GetEnvironmentVariable("SE_SUPERDROP_NETWORK_ID")) : new SuperDropWindowsNetworks();
        Notifier = e2e ? new SuperDropRecordingNotifier() : NotifierFactory?.Invoke() ?? new SuperDropNoNotifier();
        tray.Command += OnCommand;
    }

    /// <summary>The notifications lane (w_46) fills this with its toast notifier; without it the tray's dot and menu are how a question is shown. Never used under e2e.</summary>
    public static Func<ISuperDropNotifier>? NotifierFactory { get; set; }
    public ISuperDropNotifier Notifier { get; }
    public string EngineFolder { get; }
    public SuperDropHandOverRules.Role Role => role;
    public NetworkState Network => network;

    private static string? VersionOf(string path)
    {
        try { return File.Exists(path) ? FileVersionInfo.GetVersionInfo(path).ProductVersion : null; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    // ---- start and stop

    /// <summary>Takes the helper's own lock (a second helper leaves at once: false), sweeps what a run that died left, and starts looking.</summary>
    public bool Start()
    {
        if (!helperLock.TryLock()) return false;
        try { ledger.Sweep(); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        signal = SuperDropHandOverSignal.Listen(userData);
        lookThread = new Thread(LookLoop) { IsBackground = true, Name = "superdrop-helper-look" };
        lookThread.Start();
        return true;
    }

    private void LookLoop()
    {
        while (!shuttingDown)
        {
            try { Look(); }
            catch (Exception e) when (e is not (OutOfMemoryException or StackOverflowException))
            {
                // the loop goes on whatever happened: a helper that stops looking would never answer the app again
                problem = "Super Drop had a problem: " + e.GetType().Name;
                try { Console.Error.WriteLine("superdrop helper: look failed: " + e.GetType().Name); } catch (IOException) { }
            }
            try { signal!.WaitOne(TimeSpan.FromSeconds(SuperDropHandOverRules.PollSeconds)); }
            catch (ObjectDisposedException) { return; }
        }
    }

    /// <summary>Wakes the loop now (a test seam, the app's signal does the same).</summary>
    public void LookNow() => signal?.Set();

    // ---- the look

    /// <summary>Decide from the switch, the app's lock and the file on disk; act on a change of role.</summary>
    private void Look()
    {
        lock (stateGate) LookLocked();
    }

    private void LookLocked()
    {
        if (shuttingDown) return;
        looks++;
        var switchOn = SuperDropBackgroundSettings.Read(files).ReceiveWhenClosed;
        var appRunning = appLock.IsHeldByAnother();
        if ((DateTime.UtcNow - lastBundleCheck).TotalSeconds >= SuperDropHandOverRules.BundleCheckSeconds)
        {
            lastBundleCheck = DateTime.UtcNow;
            var onDisk = pretendUpdated ? null : VersionOf(exe);
            buildIsCurrent = SuperDropHandOverRules.BuildIsCurrent(ownVersion, onDisk);
            replacedByNewer = !pretendUpdated && SuperDropHandOverRules.ReplacedByNewer(buildIsCurrent, onDisk);
        }
        role = SuperDropHandOverRules.RoleFor(switchOn, appRunning, buildIsCurrent);
        switch (role)
        {
            case SuperDropHandOverRules.Role.Quit: Quit(relaunch: switchOn && replacedByNewer && !e2e); return;
            case SuperDropHandOverRules.Role.Idle: GoQuiet(); break;
            default: GoActive(); break;
        }
        LookAtWhatTheWatchNeeds(switchOn, appRunning);
        Drain();
        SyncQuestions();
    }

    private void RefreshVisibility()
    {
        var now = DateTimeOffset.UtcNow;
        var links = networks.Read();
        pending.Note(links.Any(l => l.Link.IsPending), now);
        mode = visibilityStore.Book().StateForWindows(links, null, pending.Expired(now)).Mode;
    }

    private SuperDropProfile Profile() => SuperDropProfile.FromJson(files.Read("superdrop-me"));

    private string ComputerName() => (e2e ? Environment.GetEnvironmentVariable("SE_SUPERDROP_NAME") : null) ?? Environment.MachineName;

    private ISuperDropKeyStore KeyStore() => new SuperDropDpapiFileKeyStore(userData);

    private ISuperDropHardwareIdentity Hardware() =>
        e2e && Environment.GetEnvironmentVariable("SE_SUPERDROP_HARDWARE_ID") is { Length: > 0 } fixedId ? new SuperDropFixedHardwareIdentity(fixedId) : new SuperDropWindowsHardwareIdentity();

    private void GoActive()
    {
        RefreshVisibility();
        if (network == NetworkState.Announcing) { ReannounceIfChanged(); return; }
        // the app (or a helper that is going quiet) may still hold the network name: wait for it, one look at a time
        if (!announcingLock.TryLock()) { network = NetworkState.Waiting; return; }
        // read only, and no key made: the helper never makes or changes an identity
        var (found, why) = SuperDropHelperIdentity.Load(KeyStore(), Hardware());
        if (found is null)
        {
            announcingLock.Unlock();
            network = NetworkState.Waiting;
            problem = SuperDropHelperIdentity.Sentence(why);
            return;
        }
        problem = null;
        identity = found;
        var profile = Profile();
        announcedProfile = profile;
        name = profile.EffectiveName(ComputerName(), found.Id);
        var made = MakeEngine(found);
        try { made.StartAsync().GetAwaiter().GetResult(); }
        catch (Exception e) when (e is System.Net.Sockets.SocketException or IOException or InvalidOperationException)
        {
            announcingLock.Unlock();
            network = NetworkState.Waiting;
            problem = "Super Drop could not start listening.";
            made.DisposeAsync().AsTask().GetAwaiter().GetResult();
            return;
        }
        lock (gate) engines.Add(made);
        engine = made;
        transport = MakeTransport();
        network = NetworkState.Announcing;
        announcedMode = null;
        ReannounceIfChanged();
        AttachNetwork(transport);
    }

    private ISuperDropTransport MakeTransport()
    {
        if (e2e)
            return Environment.GetEnvironmentVariable("SE_SUPERDROP_NETWORK_DIR") is { Length: > 0 } folder ? new SuperDropDirectoryTransport(folder, TimeSpan.FromMilliseconds(250)) : new SuperDropSilentTransport();
        return RealTransport?.Invoke() ?? new SuperDropDnsSdTransport();
    }

    /// <summary>The transport of a normal run (null = Windows' own DNS-SD). A test stands in nothing here: under e2e the directory transport is used.</summary>
    public static Func<ISuperDropTransport>? RealTransport { get; set; }

    private SuperDropEngine MakeEngine(SuperDropIdentity id)
    {
        var downloads = env.HomeIsOverridden ? Path.Combine(env.Home, "Downloads") : SuperExplorer.Shell.KnownPlaces.Downloads ?? Path.Combine(env.Home, "Downloads");
        var options = new SuperDropEngineOptions
        {
            Identity = id,
            Name = () => name,
            Endpoints = _ => [], // the helper never sends
            Admitter = admitter,
            Trust = trust,
            ReceiveFolder = () => receiveStore.Resolve(downloads, ProblemOfFolder).Folder,
            UserDataFolder = EngineFolder,
            LoopbackOnly = e2e,
            PreferredPort = e2e && int.TryParse(Environment.GetEnvironmentVariable("SE_SUPERDROP_DEFAULT_PORT"), out var port) ? port : null,
            AppVersion = ownVersion.Length > 0 ? AppInfo.ParseInformationalVersion(ownVersion).Version : null,
            // capabilities are earned: the helper has no resume records of the app's kind, no pairing and one line
            Capabilities = new SuperDropEngineCapabilities { Resume = true, Pair = false, Lines = 1 }, // Pair stays off: a pairing needs a person and a writable trust store, and the helper only reads it
            // a resume for a transfer this engine does not hold may be the app's: "later", never "unknown" (§13.8)
            AnswerUnknownResumeAsLater = true,
        };
        var made = new SuperDropEngine(options);
        made.ListChanged += OnListChanged;
        made.QuestionAsked += _ => OnListChanged();
        return made;
    }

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

    /// <summary>A change of mode, name or colour is announced (or withdrawn) within a look.</summary>
    private void ReannounceIfChanged()
    {
        var transport = this.transport;
        var engine = this.engine;
        var identity = this.identity;
        if (network != NetworkState.Announcing || transport is null || engine is null || identity is null) return;
        var profile = Profile();
        var profileChanged = profile != announcedProfile;
        if (announcedMode == mode && !profileChanged) return;
        announcedMode = mode;
        if (profileChanged) { announcedProfile = profile; name = profile.EffectiveName(ComputerName(), identity.Id); }
        try
        {
            if (mode.Wire() is { } wire)
            {
                var hello = SuperDropHello.Create(identity.Id, name, SuperDropOS.Windows, null, wire, profile.Colour, AppInfo.ParseInformationalVersion(ownVersion).Version);
                transport.AnnounceAsync(identity.Id, hello.ToTxt(), engine.Port).GetAwaiter().GetResult();
                announcements++;
            }
            else if (transport.Status.Announcing) transport.WithdrawAsync().GetAwaiter().GetResult();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { problem = "Super Drop could not announce this PC."; }
    }

    /// <summary>
    /// Stop announcing and taking new questions. <b>The transport first, the lock after</b>: a shared-folder record of a test is named by the ID, so the next one to
    /// announce (the app) must not find ours still there. Lines that are already open go on (the engine is kept until they end).
    /// </summary>
    private void GoQuiet()
    {
        if (network == NetworkState.Stopped) return;
        var quiet = transport;
        var old = engine;
        transport = null;
        engine = null;
        // StopAdvertising, StopListening, then ReleaseAnnouncingLock
        if (quiet is not null)
        {
            try { quiet.WithdrawAsync().GetAwaiter().GetResult(); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            quiet.DisposeAsync().AsTask().GetAwaiter().GetResult();
        }
        old?.StopListeningAsync().GetAwaiter().GetResult();
        QuietTheWatch(); // the radio too goes before the name is let go (§22.6)
        announcingLock.Unlock();
        network = NetworkState.Stopped;
        announcedMode = null;
        lastQuiet = DateTime.UtcNow;
    }

    /// <summary>A quiet engine is let go once its last transfer is over.</summary>
    private void Drain()
    {
        List<SuperDropEngine> done;
        lock (gate) done = engines.Where(e => e != engine && e.Incoming.All(i => i.IsFinished)).ToList();
        foreach (var finished in done)
        {
            lock (gate) engines.Remove(finished);
            finished.DisposeAsync().AsTask().GetAwaiter().GetResult();
        }
    }

    /// <summary>Leave: the switch is off, or this build was replaced. Everything is closed first.</summary>
    private void Quit(bool relaunch)
    {
        lock (stateGate) QuitLocked(relaunch);
    }

    private void QuitLocked(bool relaunch)
    {
        if (shuttingDown) return;
        shuttingDown = true;
        List<SuperDropEngine> all;
        lock (gate) all = [.. engines];
        foreach (var e in all) { try { e.PauseAllAsync().Wait(TimeSpan.FromSeconds(4)); } catch (Exception ex) when (ex is AggregateException or ObjectDisposedException or InvalidOperationException) { } } // paused, not cancelled: the other computer continues it (here or in the app)
        foreach (var id in notified.ToList()) Notifier.Remove(id);
        var quiet = transport;
        transport = null;
        engine = null;
        if (quiet is not null)
        {
            try { quiet.WithdrawAsync().GetAwaiter().GetResult(); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            quiet.DisposeAsync().AsTask().GetAwaiter().GetResult();
        }
        foreach (var e in all) e.DisposeAsync().AsTask().GetAwaiter().GetResult();
        FinishWatch();
        announcingLock.Unlock();
        network = NetworkState.Stopped;
        helperLock.Unlock();
        if (relaunch) SuperDropHelperProcess.Start(exe, null);
        // the seam answers the test one last time before the process goes
        tray.Post(() => { });
        Task.Delay(e2e ? 400 : 0).ContinueWith(_ => tray.Quit(), TaskScheduler.Default);
    }

    /// <summary>The app is closing the helper from outside (a test's quit, the installer): the same as turning off, without touching the switch.</summary>
    public void Stop() => Quit(relaunch: false);

    /// <summary>"Turn off" in the menu: the switch, the Run value and this process, at once. The helper only ever writes "off".</summary>
    public void TurnOff()
    {
        turnedOff = true;
        files.Write(SuperDropBackgroundSettings.Name, (SuperDropBackgroundSettings.Read(files) with { ReceiveWhenClosed = false }).ToJson());
        run.Write(null);
        SuperDropHandOverSignal.Post(userData);
        Quit(relaunch: false);
    }

    // ---- what the person is shown

    private void OnListChanged() => SyncQuestions();

    private IReadOnlyList<SuperDropIncoming> OpenQuestions()
    {
        List<SuperDropEngine> all;
        lock (gate) all = [.. engines];
        return all.SelectMany(e => e.Incoming).Where(i => i.State == SuperDropIncomingState.Asking && i.Question.IsOpen).ToList();
    }

    private readonly object syncing = new();

    /// <summary>The tray, the notifier and the history follow the engines' lists.</summary>
    private void SyncQuestions()
    {
        lock (syncing)
        {
            List<SuperDropEngine> all;
            lock (gate) all = [.. engines];
            foreach (var incoming in all.SelectMany(e => e.Incoming))
            {
                if (watching.Add(incoming.TransferId)) incoming.Changed += _ => SyncQuestions();
                if (incoming.State == SuperDropIncomingState.Asking && incoming.Question.IsOpen)
                {
                    if (notified.Add(incoming.TransferId)) Notifier.Question(incoming, incoming.Pairing?.Code);
                }
                else if (notified.Remove(incoming.TransferId)) Notifier.Remove(incoming.TransferId);
                if (incoming.IsFinished && recorded.Add(incoming.TransferId)) Finished(incoming);
            }
            var open = OpenQuestions();
            tray.Update(
                SuperDropTrayMenu.Build(open.Select(q => new SuperDropTrayQuestion(q.TransferId, q.Peer.Name, What(q), q.Pairing?.Code)).ToList(), problem),
                SuperDropTrayMenu.Tooltip(open.Count), open.Count > 0);
        }
    }

    private static string What(SuperDropIncoming q) =>
        q.Offer is null ? "files" : $"{(q.Offer.IsOneFile ? "“" + SuperDropOfferText.Label(q.Offer) + "”" : SuperDropOfferText.Label(q.Offer))} · {Formatting.FormatSize(q.Offer.Size)}";

    /// <summary>A transfer ended: the helper's own history and, for what arrived or could not be saved, a word through the notifier.</summary>
    private void Finished(SuperDropIncoming t)
    {
        var outcome = t.State switch
        {
            SuperDropIncomingState.Saved => SuperDropOutcome.Received,
            SuperDropIncomingState.Declined => SuperDropOutcome.Declined,
            SuperDropIncomingState.TimedOut => SuperDropOutcome.NoAnswer,
            SuperDropIncomingState.Cancelled => SuperDropOutcome.Cancelled,
            _ => SuperDropOutcome.Failed,
        };
        var names = t.State == SuperDropIncomingState.Saved && t.SavedPaths.Count > 0 ? t.SavedPaths.Select(Path.GetFileName).OfType<string>() : t.Offer?.Items.Select(i => i.Name) ?? [];
        try
        {
            history.Record(new SuperDropHistoryEntry(
                t.TransferId, DateTimeOffset.UtcNow, SuperDropDirection.Received, outcome, t.Peer.Id.Text, t.Peer.Name, names, t.Offer?.Size ?? 0,
                outcome == SuperDropOutcome.Failed ? t.Sentence : null, t.State == SuperDropIncomingState.Saved ? t.SavedPaths : null));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        var label = t.Offer is null ? "files" : SuperDropOfferText.Label(t.Offer);
        if (t.State == SuperDropIncomingState.Saved) Notifier.Outcome(t, $"“{label}” arrived", $"from {t.Peer.Name}", t.SavedPaths.FirstOrDefault());
        else if (t.State == SuperDropIncomingState.Failed && t.Question.Answered == SuperDropAnswer.Accept)
            Notifier.Outcome(t, $"“{label}” could not be saved", t.Sentence ?? "Something went wrong.", null);
    }

    // ---- what the person pressed

    private void OnCommand(string id)
    {
        if (id.StartsWith("accept:", StringComparison.Ordinal)) Answer(id["accept:".Length..], SuperDropAnswer.Accept);
        else if (id.StartsWith("decline:", StringComparison.Ordinal)) Answer(id["decline:".Length..], SuperDropAnswer.Decline);
        else if (id == SuperDropTrayMenu.OpenApp) OpenSuperExplorer();
        else if (id == SuperDropTrayMenu.OpenSettings) OpenSettings();
        else if (id == SuperDropTrayMenu.TurnOff) TurnOff();
    }

    public bool Answer(string transferId, SuperDropAnswer answer)
    {
        List<SuperDropEngine> all;
        lock (gate) all = [.. engines];
        foreach (var e in all)
            if (e.Incoming.Any(i => i.TransferId == transferId)) return e.Answer(transferId, answer, SuperDropAnswerRoute.Menu);
        return false;
    }

    public void OpenSuperExplorer()
    {
        lock (opened) opened.Add(new() { ["kind"] = "app" });
        if (!e2e) SuperDropHelperProcess.Start(exe, null);
    }

    /// <summary>"Super Drop settings…": a marker file the app reads (at launch, and while it runs) and the app itself. No URL scheme, no pipe of the app's.</summary>
    public void OpenSettings()
    {
        lock (opened) opened.Add(new() { ["kind"] = "settings" });
        try
        {
            Directory.CreateDirectory(locks.Folder);
            File.WriteAllBytes(Path.Combine(locks.Folder, SuperDropHandOverNames.OpenSettingsMarker), []);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        if (!e2e) SuperDropHelperProcess.Start(exe, null);
    }

    // ---- test seams (reachable only through the e2e pipe, which exists only in a build with test seams)

    /// <summary>Commands of the helper's e2e pipe that belong to a later part (the Bluetooth watch); null = not known.</summary>
    public object? TestCommand(string command, System.Text.Json.JsonElement request) => TestCommandOfTheWatch(command, request);

    public void PretendUpdated() { pretendUpdated = true; lastBundleCheck = DateTime.MinValue; LookNow(); }

    public object State()
    {
        List<SuperDropEngine> all;
        lock (gate) all = [.. engines];
        var incoming = all.SelectMany(e => e.Incoming).ToList();
        string? recording = null;
        object? posted = null;
        if (Notifier is SuperDropRecordingNotifier r) { lock (r.Posted) posted = new { questions = r.Posted.ToList(), removed = r.Removed.ToList(), outcomes = r.Outcomes.ToList() }; recording = r.Name; }
        var open = OpenQuestions();
        var t = transport;
        var en = engine;
        return new
        {
            pid = Environment.ProcessId, role = role.ToString().ToLowerInvariant(), network = network.ToString().ToLowerInvariant(), problem, looks, announcements,
            id = identity?.Id.Text, name, mode = mode.Token(), announcing = t?.Status.Announcing ?? false, port = en?.Port ?? 0,
            transport = t?.GetType().Name, engines = all.Count, ownVersion, buildIsCurrent, turnedOff, shuttingDown, asleep,
            locks = new { app = appLock.IsHeldByAnother(), announcing = announcingLock.IsHeld, helper = helperLock.IsHeld },
            tray = new { shown = tray.IsShown, dot = tray.HasDot, tooltip = tray.Tooltip, adds = tray.Adds, commands = tray.CommandsRun, lines = tray.Menu.Select(l => new { id = l.Id, text = l.Text, enabled = l.Enabled, kind = l.Kind.ToString().ToLowerInvariant() }) },
            questions = open.Select(q => new { id = q.TransferId, from = q.Peer.Name, peer = q.Peer.Id.Text, what = What(q), state = q.State.ToString() }),
            incoming = incoming.Select(i => new { id = i.TransferId, from = i.Peer.Name, state = i.State.ToString().ToLowerInvariant(), saved = i.SavedPaths, bytes = i.Bytes, sentence = i.Sentence, withoutAsking = i.AcceptedWithoutAsking }),
            notifier = Notifier.Name, notifications = posted, opened = opened.ToList(), run = new { kind = run.Kind, value = run.Read() },
            history = history.Own().Entries.Select(h => new { id = h.Id, outcome = h.Outcome.ToString().ToLowerInvariant(), peer = h.PeerName, names = h.Names }),
            quietFor = lastQuiet is { } q2 ? (DateTime.UtcNow - q2).TotalSeconds : (double?)null,
            watch = WatchState(),
        };
    }

    partial void LookAtWhatTheWatchNeeds(bool switchOn, bool appRunning);
    partial void FinishWatch();
    private partial object? TestCommandOfTheWatch(string command, System.Text.Json.JsonElement request);
    private partial object? WatchState();
}
