using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Features.Transfers;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>What shows a question outside the app's window (a toast), and takes it away when it is answered elsewhere. A no-op until w_46 fills it.</summary>
public interface ISuperDropNotifier
{
    /// <summary>A question waits for an answer.</summary>
    void Question(SuperDropIncoming incoming, string? code);
    /// <summary>It was answered (or withdrawn) somewhere else: the toast goes.</summary>
    void Remove(string transferId);
    /// <summary>Files arrived while nobody looked, or could not be saved.</summary>
    void Outcome(SuperDropIncoming incoming, string title, string detail, string? showPath);
    /// <summary>A trusted computer's files are taken without a question (§16.7): the person is told.</summary>
    void Receiving(SuperDropIncoming incoming);
    string Name { get; }
}

/// <summary>
/// The app's use of the engine (w_45 and after): makes it, turns every transfer it holds into a row of the transfers list and, while a question
/// waits, into a card; journals what arrived, remembers what happened (the history) and pauses everything when the app ends.
/// Everything here runs on the UI thread; the engine's events are marshalled onto it.
/// </summary>
public sealed partial class SuperDropExchanges
{
    private static readonly ConditionalWeakTable<AppServices, SuperDropExchanges> All = [];

    public static SuperDropExchanges For(AppServices services) => All.GetValue(services, s => new SuperDropExchanges(s));

    /// <summary>Set by <see cref="SuperDropSendFeature"/> at registration: the service asks for its listener here.</summary>
    internal static void Install() => SuperDropService.HostFactory = service => For(service.AppServices).MakeHost(service);

    private readonly AppServices services;
    private readonly DispatcherQueue queue;
    private readonly TransferCenter center;
    private readonly List<WindowContext> windows = [];
    private readonly Dictionary<SuperDropTransferBase, Row> rows = new(ReferenceEqualityComparer.Instance); // by the object: a send gets its id only after it began
    private readonly HashSet<object> watching = [];
    private readonly HashSet<string> recorded = [];
    private SuperDropService? service;
    private SuperDropEngine? engine;
    private SuperDropHistoryStore? history;
    private bool pauseHookAdded;

    private SuperDropExchanges(AppServices services)
    {
        this.services = services;
        queue = DispatcherQueue.GetForCurrentThread() ?? throw new InvalidOperationException("Super Drop's exchanges start on the UI thread.");
        center = TransferCenter.For(services);
        Notifier = new SuperDropNoNotifier();
        SuperDropToastLaunch.Arrived += () => queue.TryEnqueue(TakeToastLaunches);
        queue.TryEnqueue(TakeToastLaunches);
    }

    private void TakeToastLaunches() { foreach (var launch in SuperDropToastLaunch.Take()) ToastActivatedByLaunch(launch); }

    public AppServices Services => services;
    public SuperDropEngine? Engine => engine;
    public ISuperDropNotifier Notifier { get; set; }
    public bool IsE2E => services.Environment.IsE2E;
    /// <summary>Every change of what the cards, nodes and lists show (a transfer, a question, a pairing).</summary>
    public event Action? Changed;
    public int Answers { get; private set; }
    public IReadOnlyList<string> ShownFromHistory { get; set; } = [];
    public List<object> AnswerLog { get; } = [];
    public string? LastRefusal { get; private set; }
    public List<string> Told { get; } = [];

    private string? Env(string name) => IsE2E ? Environment.GetEnvironmentVariable(name) : null;

    // ---- the windows (to select what arrived, to show a sentence)

    public void Watch(WindowContext window)
    {
        if (windows.Contains(window)) return;
        windows.Add(window);
        window.WhenClosed(() => windows.Remove(window));
    }

    public IReadOnlyList<WindowContext> Windows => windows;
    /// <summary>What Super Drop did, in <c>superdrop.log</c> beside the settings (see <see cref="SuperDropLog"/>).</summary>
    public SuperDropLog Log => log ??= new SuperDropLog(System.IO.Path.Combine(services.Environment.UserData, "superdrop.log"));
    private SuperDropLog? log;

    public WindowContext? Front => windows.FirstOrDefault(w => !w.IsClosed && w.Host is not null) ?? windows.FirstOrDefault();

    // ---- making the engine

    private ISuperDropListenerHost? MakeHost(SuperDropService owner)
    {
        service = owner;
        owner.KeepOnMap = id => engine?.Outgoing.Any(o => o.Peer.Id == id && IsPaused(o)) == true || engine?.Incoming.Any(i => i.Peer.Id == id && IsPaused(i)) == true;
        history = new SuperDropHistoryStore(new SuperDropSettingsFiles(services.Environment.UserData), isApp: true);
        engine = new SuperDropEngine(Options(owner));
        Log.Write("start", owner.Identity?.Id.Short, "version " + typeof(SuperDropExchanges).Assembly.GetName().Version);
        InstallNotifier();
        UpdateNotificationNotice();
        engine.ListChanged += () => queue.TryEnqueue(() => { SyncAll(); Log.Engine(engine?.LogLines ?? []); });
        engine.QuestionAsked += incoming => queue.TryEnqueue(() => { Watching(incoming); Sync(incoming); });
        engine.PairingAsked += info => queue.TryEnqueue(() => OnPairing(info));
        owner.TrustWithdrawn += id => engine?.Forget(id);
        owner.NetworkChanged += reason => { Log.Write("network", null, reason.ToString()); engine?.NetworkChanged(); RetryTypedLater(); }; // a wake or a new network: lines that were retrying hurry (§13), typed computers are tried again (§19.4)
        engine.PeerSeen += seen => queue.TryEnqueue(() => OnPeerSeen(seen));
        if (!pauseHookAdded)
        {
            pauseHookAdded = true;
            // the last window closing, or quitting: what was accepted is paused on both sides (§13.3), never cancelled
            center.AddPauseHook(() =>
            {
                try { engine?.PauseAllAsync().Wait(TimeSpan.FromSeconds(4)); }
                catch (Exception e) when (e is AggregateException or ObjectDisposedException or InvalidOperationException) { }
            });
        }
        RetryTypedLater(); // at launch: the remembered typed computers, once the networks have been read
        return new EngineHost(engine, loopbackOnly: IsE2E);
    }

    private SuperDropEngineOptions Options(SuperDropService owner)
    {
        TimeSpan? Millis(string name) => int.TryParse(Env(name), out var ms) && ms > 0 ? TimeSpan.FromMilliseconds(ms) : null;
        var defaults = new SuperDropEngineTimings();
        var timings = new SuperDropEngineTimings
        {
            Answer = Millis("SE_SUPERDROP_ANSWER_TIMEOUT_MS") ?? defaults.Answer,
            Pairing = Millis("SE_SUPERDROP_PAIRING_MS") ?? defaults.Pairing,
            ContactLimit = Millis("SE_SUPERDROP_CONTACT_LIMIT_MS") ?? defaults.ContactLimit,
        };
        return new SuperDropEngineOptions
        {
            Identity = owner.Identity!,
            Name = () => owner.MyName,
            Endpoints = id => owner.EndpointsOf(id),
            WaitForEndpoint = (id, cancel) => owner.WaitForLiveEndpointAsync(id, cancel),
            KnownPeer = id => owner.Peer(id) is { } p ? new SuperDropPeerRef(p.Id, p.Name, p.Hello.OS.Token) : null,
            Admitter = owner.Admitter,
            Trust = owner.Trust,
            ReceiveFolder = () => owner.ReceiveResolutionFresh.Folder,
            UserDataFolder = services.Environment.UserData,
            Clock = () => owner.Clock(),
            Capabilities = Capabilities(),
            Timings = timings,
            LoopbackOnly = IsE2E,
            PreferredPort = owner.WantedPort, // §19.3: the default port first for a computer that shows itself, any port for "Nobody"
            AppVersion = AppInfo.VersionOf(System.Reflection.Assembly.GetEntryAssembly() ?? typeof(SuperDropExchanges).Assembly).Version,
            Volume = IsE2E ? VolumeStandIn() : null,
            // a test makes an older or newer computer (§19.5): the protocol numbers it speaks, e.g. "2" or "1,2"
            Protocols = IsE2E && Env("SE_SUPERDROP_PROTOCOLS") is { Length: > 0 } numbers && ParseProtocols(numbers) is { Count: > 0 } list ? list : [1],
            SignalHost = SuperDropBluetoothCenter.For(services),   // NB13: signal lines (§20.4) are taken before any question exists
            TicketSpender = (sender, offer) => SuperDropPassOnCenter.For(services).SpendTicket(sender, offer),   // NB16: a passed-on question already answered yes
        };
    }

    /// <summary>What this app says it can do (brief, "capabilities are earned"): only what the session layer completely does.</summary>
    private static SuperDropEngineCapabilities Capabilities() => SuperDropEngineCapabilities.Default; // pairing is earned; resume and lines when the sessions lane finishes them

    private static List<int> ParseProtocols(string text) => [.. text.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Select(t => int.TryParse(t, out var n) && n > 0 ? n : 0).Where(n => n > 0)];

    private Func<string, SuperDropVolumeFacts>? VolumeStandIn()
    {
        long? free = long.TryParse(Env("SE_SUPERDROP_FREE_BYTES"), out var f) ? f : null;
        long? max = long.TryParse(Env("SE_SUPERDROP_MAX_FILE_BYTES"), out var m) ? m : null;
        return free is null && max is null ? null : path => { var real = SuperDropVolume.Read(path); return real with { FreeBytes = free ?? real.FreeBytes, MaxFileSize = max ?? real.MaxFileSize }; };
    }

    /// <summary>The service's listener is the engine.</summary>
    private sealed class EngineHost(SuperDropEngine engine, bool loopbackOnly) : ISuperDropListenerHost, ISuperDropPortMovable
    {
        public int Port => engine.Port;
        public bool WillAskFirewall => !loopbackOnly;
        public Task StartAsync() => engine.StartAsync();
        public Task StopAsync() => engine.PauseAllAsync();
        public Task<bool> MoveToAsync(int port) => engine.MoveListenerAsync(port);
    }

    // ---- following the engine

    private void Watching(SuperDropTransferBase transfer)
    {
        if (watching.Add(transfer)) transfer.Changed += _ => queue.TryEnqueue(() => Sync(transfer));
    }

    private void SyncAll()
    {
        if (engine is null) return;
        foreach (var incoming in engine.Incoming.ToList()) { Watching(incoming); Sync(incoming); }
        foreach (var outgoing in engine.Outgoing.ToList()) { Watching(outgoing); Sync(outgoing); }
        foreach (var info in engine.Pairings.ToList()) if (info.Alone) OnPairing(info);
        SuperDropSeams.Refresh();
        Changed?.Invoke();
    }

    /// <summary>A computer the engine learned something about on an authenticated line (a rename, a key): the trust store keeps the name and key.</summary>
    private void OnPeerSeen(SuperDropPeerRef seen)
    {
        service?.ChangeTrust(book => { if (book.IsTrusted(seen.Id)) book.NoteName(seen.Id, seen.Name); });
    }

    // ---- one transfer

    private sealed class Row
    {
        public readonly string Key = "sd-" + Guid.NewGuid().ToString("N");
        public ExternalTransfer? External;
        public TransferRate Rate = new();
        public bool Journaled, Settled, Notified, Removed;
        public CancellationTokenSource? Dismiss;
        public bool QuestionShown;
        public bool Ended;
    }

    private Row RowOf(SuperDropTransferBase transfer)
    {
        if (!rows.TryGetValue(transfer, out var row)) rows[transfer] = row = new Row();
        return row;
    }

    public int Syncs { get; private set; }

    public void Sync(SuperDropTransferBase transfer)
    {
        Syncs++;
        var row = RowOf(transfer);
        if (transfer is SuperDropIncoming incoming) SyncIncoming(incoming, row);
        else if (transfer is SuperDropOutgoing outgoing) SyncOutgoing(outgoing, row);
        SuperDropSeams.Refresh();
        Changed?.Invoke();
    }

    private void SyncIncoming(SuperDropIncoming t, Row row)
    {
        var key = t.TransferId;
        if (t.State == SuperDropIncomingState.Asking && t.Question.IsOpen)
        {
            if (!row.QuestionShown)
            {
                row.QuestionShown = true;
                center.SetQuestion(key, () => new SuperDropQuestionCard(this, t, SuperDropCardStyle.Popover));
                Notifier.Question(t, t.Pairing?.Code);
            }
            else center.SetQuestion(key, () => new SuperDropQuestionCard(this, t, SuperDropCardStyle.Popover));
            return;
        }
        if (row.QuestionShown)
        {
            row.QuestionShown = false;
            center.RemoveQuestion(key);
            Notifier.Remove(key);
        }
        var accepted = t.AcceptedWithoutAsking || t.Question.Answered == SuperDropAnswer.Accept || t.State is SuperDropIncomingState.Receiving or SuperDropIncomingState.Saved
            or SuperDropIncomingState.Paused or SuperDropIncomingState.NoContact;
        if (accepted) Show(t, row);
        if (t.AcceptedWithoutAsking && !row.Notified) { row.Notified = true; Notifier.Receiving(t); }
        if (t.State == SuperDropIncomingState.Saved && !row.Journaled)
        {
            row.Journaled = true;
            Arrived(t);
        }
        if (IsOver(t) && !row.Ended) { row.Ended = true; Record(t); OutcomeNotice(t); }
    }

    private void SyncOutgoing(SuperDropOutgoing t, Row row)
    {
        Show(t, row);
        if (IsOver(t) && !row.Ended) { row.Ended = true; Record(t); }
    }

    private static bool IsOver(SuperDropIncoming t) => t.State is SuperDropIncomingState.Saved or SuperDropIncomingState.Declined or SuperDropIncomingState.TimedOut
        or SuperDropIncomingState.Cancelled or SuperDropIncomingState.Failed;

    private static bool IsOver(SuperDropOutgoing t) => t.State is SuperDropOutgoingState.Sent or SuperDropOutgoingState.Declined or SuperDropOutgoingState.NoAnswer
        or SuperDropOutgoingState.Cancelled or SuperDropOutgoingState.Failed;

    /// <summary>A transfer with this computer is paused or has no contact.</summary>
    public bool HasWaitingTransfer(SuperDropId id) =>
        engine?.Outgoing.Any(o => o.Peer.Id == id && IsPaused(o)) == true || engine?.Incoming.Any(i => i.Peer.Id == id && IsPaused(i)) == true;

    private static bool IsPaused(SuperDropTransferBase t) => t is SuperDropIncoming { State: SuperDropIncomingState.Paused or SuperDropIncomingState.NoContact }
        or SuperDropOutgoing { State: SuperDropOutgoingState.Paused or SuperDropOutgoingState.NoContact };

    private static bool IsNoContact(SuperDropTransferBase t) => t is SuperDropIncoming { State: SuperDropIncomingState.NoContact } or SuperDropOutgoing { State: SuperDropOutgoingState.NoContact };

    private void Show(SuperDropTransferBase t, Row row)
    {
        var over = t is SuperDropIncoming i ? IsOver(i) : IsOver((SuperDropOutgoing)t);
        // a question that was declined, or that nobody answered, is no transfer: it has no row (the history keeps it)
        if (t is SuperDropIncoming { State: SuperDropIncomingState.Declined or SuperDropIncomingState.TimedOut } && row.External is null) return;
        row.Rate.Add(t.Bytes, (DateTimeOffset.UtcNow - t.Started).TotalSeconds);
        if (row.Removed) return;
        var state = Describe(t, row, over);
        if (row.External is null || row.External.IsDismissed)
        {
            row.External = center.BeginExternal(row.Key, state, () => engine?.Cancel(t.TransferId), Math.Max(1, t.TotalBytes));
            if (over) row.External.Stay(state);
            return;
        }
        if (over || IsPaused(t))
        {
            if (over) row.External.Stay(state); else row.External.Update(state);
        }
        else row.External.Update(state);
        if (over) ScheduleDismiss(t, row);
    }

    private void ScheduleDismiss(SuperDropTransferBase t, Row row)
    {
        // "Sent" / "Saved" with nothing more to say leaves by itself; every other ending stays until the person removes it
        var plain = t is SuperDropIncoming { State: SuperDropIncomingState.Saved } or SuperDropOutgoing { State: SuperDropOutgoingState.Sent } && t.NamesChanged is null or { Count: 0 };
        if (!plain || row.Dismiss is not null) return;
        row.Dismiss = new CancellationTokenSource();
        var token = row.Dismiss.Token;
        var wait = IsE2E ? TimeSpan.FromSeconds(int.TryParse(Env("SE_SUPERDROP_ROW_SECONDS"), out var s) ? s : 8) : TimeSpan.FromSeconds(8);
        _ = Task.Delay(wait, token).ContinueWith(_ => queue.TryEnqueue(() => row.External?.Dismiss()), token, TaskContinuationOptions.OnlyOnRanToCompletion, TaskScheduler.Default);
    }

    internal static string LabelOf(SuperDropTransferBase t) => t switch
    {
        SuperDropIncoming { Offer: { } offer } => SuperDropOfferText.Label(offer),
        SuperDropOutgoing { Offer: { } offer } => SuperDropOfferText.Label(offer),
        SuperDropOutgoing o when o.Sources.Count == 1 => Path.GetFileName(o.Sources[0].TrimEnd('\\', '/')),
        SuperDropOutgoing o => Formatting.ItemCount(o.Sources.Count),
        _ => "files",
    };

    internal static string Plain(string text) => SuperDropNotificationText.OneLine(text);

    private ExternalState Describe(SuperDropTransferBase t, Row row, bool over)
    {
        var incoming = t is SuperDropIncoming;
        var peer = Plain(t.Peer.Name);
        var title = incoming ? $"Receiving “{LabelOf(t)}” from {peer}" : $"Sending “{LabelOf(t)}” to {peer}";
        var actions = new List<ExternalAction>();
        string line;
        double? fraction = null;
        var waiting = false;
        if (over)
        {
            line = EndSentence(t, peer);
            if (t.NamesChanged is { Count: > 0 } names)
            {
                var changed = NamesSentence(names.Count, incoming, peer);
                line = line is "Sent" or "Saved" ? changed : line + " — " + changed;
                actions.Add(new ExternalAction("Show", () => _ = ShowNamesAsync(t, names)));
            }
            if (t is SuperDropIncoming { State: SuperDropIncomingState.Saved } saved && saved.SavedPaths.Count > 0)
                actions.Add(new ExternalAction("Show in Explorer", () => ShowInExplorer(saved.SavedPaths)));
            actions.Add(new ExternalAction("Remove", () => { row.External?.Dismiss(); row.Dismiss?.Cancel(); }));
            title = title.Replace("Receiving", "Received", StringComparison.Ordinal).Replace("Sending", "Sent", StringComparison.Ordinal);
            if (t.State() is "declined" or "noanswer" or "cancelled" or "failed") title = incoming ? $"“{LabelOf(t)}” from {peer}" : $"“{LabelOf(t)}” to {peer}";
        }
        else if (IsPaused(t))
        {
            waiting = true;
            line = IsNoContact(t) ? $"No contact with {peer} for 24 hours" : $"Paused — waiting for {peer}";
            actions.Add(new ExternalAction("Try again", () => engine?.TryAgain(t.TransferId)));
            if (IsNoContact(t)) actions.Add(new ExternalAction("Remove", () => { row.Removed = true; engine?.Remove(t.TransferId); row.External?.Dismiss(); }));
        }
        else if (t is SuperDropOutgoing { State: SuperDropOutgoingState.Preparing }) line = "Preparing…";
        else if (t is SuperDropOutgoing { State: SuperDropOutgoingState.Waiting } w)
        {
            waiting = w.QueuePosition > 0;
            line = w.QueuePosition > 0 ? "Waiting for the transfer before it…" : $"Waiting for {peer} to answer…";
        }
        else
        {
            var speed = row.Rate.BytesPerSecond > 0 && t.Bytes > 0 ? row.Rate.BytesPerSecond : (double?)null;
            string? left = null;
            if (speed is { } s && t.TotalBytes > t.Bytes && (DateTimeOffset.UtcNow - t.Started) > TransferText.TimeLeftAfter) left = TransferText.TimeLeft((t.TotalBytes - t.Bytes) / s);
            line = TransferText.ProgressLine(t.Bytes, t.TotalBytes > 0 ? t.TotalBytes : null, speed, left);
            if (speed is { } rate && t.Road is { } road && SuperDropRoads.Word(road) is not null)
            {
                var plain = TransferText.Speed(rate);
                line = line.Replace(plain, SuperDropRoads.Line(plain, road), StringComparison.Ordinal);
            }
            fraction = t.TotalBytes > 0 ? Math.Clamp((double)t.Bytes / t.TotalBytes, 0, 1) : null;
        }
        var current = t.CurrentFile is { Length: > 0 } file ? Plain(file) : "";
        if (SuperDropOfferText.Links(t.Links) is { } links) current = current.Length == 0 ? links : current + " · " + links;
        return new ExternalState(title) { Line = line, Current = current, Fraction = fraction, Waiting = waiting, Actions = actions };
    }

    private static string EndSentence(SuperDropTransferBase t, string peer)
    {
        if (t.Sentence is { Length: > 0 } said) return said;
        var incoming = t is SuperDropIncoming;
        if (t.Outcome is { } outcome)
            return incoming ? SuperDropWireOutcomeText.ForReceiver(outcome, peer) : SuperDropWireOutcomeText.ForSender(outcome, peer, t.TotalBytes);
        return t switch
        {
            SuperDropIncoming { State: SuperDropIncomingState.Saved } => "Saved",
            SuperDropOutgoing { State: SuperDropOutgoingState.Sent } => "Sent",
            SuperDropIncoming { State: SuperDropIncomingState.Declined } or SuperDropOutgoing { State: SuperDropOutgoingState.Declined } => "Declined",
            SuperDropIncoming { State: SuperDropIncomingState.TimedOut } or SuperDropOutgoing { State: SuperDropOutgoingState.NoAnswer } => "No answer",
            SuperDropIncoming { State: SuperDropIncomingState.Cancelled } or SuperDropOutgoing { State: SuperDropOutgoingState.Cancelled } => "Cancelled",
            _ => "Failed",
        };
    }

    internal static string NamesSentence(int count, bool incoming, string peer) => incoming
        ? (count == 1 ? "1 name was changed to fit this PC" : $"{count} names were changed to fit this PC")
        : (count == 1 ? $"1 name was changed on {peer}" : $"{count} names were changed on {peer}");

    // ---- what arrived

    private void Arrived(SuperDropIncoming t)
    {
        if (t.SavedPaths.Count == 0) return;
        services.Journal.Record(JournalOp.Receive, t.SavedPaths.Select(p => new JournalItem(null, PathUtil.Normalize(p))).ToList());
        _ = SelectArrivalsAsync(t.SavedPaths);
    }

    /// <summary>What arrived is selected in every pane that shows its folder.</summary>
    private async Task SelectArrivalsAsync(IReadOnlyList<string> paths)
    {
        foreach (var window in windows.ToList())
        {
            if (window.IsClosed) continue;
            foreach (var pane in window.Model.State.Tabs.SelectMany(t => t.Panes).Where(p => p.ListsFolder).ToList())
            {
                var here = paths.Where(p => PathUtil.Same(PathUtil.Parent(p), pane.Path)).Select(PathUtil.Normalize).ToList();
                if (here.Count == 0) continue;
                await window.Model.ReloadAsync(pane.Id);
                window.Model.SetSelection(pane.Id, here);
            }
        }
    }

    private void OutcomeNotice(SuperDropIncoming t)
    {
        var peer = Plain(t.Peer.Name);
        var folder = Path.GetFileName(t.DestinationFolder.TrimEnd('\\', '/'));
        switch (t.State)
        {
            case SuperDropIncomingState.Saved when t.SavedPaths.Count > 0 && Quiet():
                Notifier.Outcome(t, $"{Path.GetFileName(t.SavedPaths[0])} arrived from “{peer}”", folder.Length > 0 ? "Saved in " + folder : "Saved", t.SavedPaths[0]);
                break;
            case SuperDropIncomingState.Failed when Quiet():
                Notifier.Outcome(t, $"{LabelOf(t)} from “{peer}” could not be saved", EndSentence(t, peer), null);
                break;
            case SuperDropIncomingState.Cancelled when Quiet() && t.Question.Answered == SuperDropAnswer.Accept:
                Notifier.Outcome(t, $"“{peer}” cancelled sending {LabelOf(t)}", "Nothing was saved.", null);
                break;
        }
    }

    /// <summary>A second notification only for a person who has not seen it happen (§ NB3).</summary>
    private bool Quiet() => SuperDropNotificationRules.NotifyOutcome(appIsActive: AppActive(), hasWindow: windows.Any(w => !w.IsClosed));

    /// <summary>Is one of this app's windows the one in front? Under a test the app always says yes (a test moves it by <c>superdrop.test.app-inactive</c>); a real run asks Windows.</summary>
    internal Func<bool> ActiveProbe { get; set; } = () => IsE2EProcess || ForegroundIsThisApp();

    private static bool IsE2EProcess => Environment.GetEnvironmentVariable("SE_E2E") == "1";

    [System.Runtime.InteropServices.DllImport("user32.dll")] private static extern nint GetForegroundWindow();
    [System.Runtime.InteropServices.DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(nint window, out uint processId);

    private static bool ForegroundIsThisApp()
    {
        var front = GetForegroundWindow();
        return front != 0 && GetWindowThreadProcessId(front, out var pid) != 0 && pid == (uint)Environment.ProcessId;
    }
    private bool AppActive() => ActiveProbe();

    // ---- history (§18.4)

    private void Record(SuperDropTransferBase t)
    {
        if (history is null || !recorded.Add(t.TransferId)) return;
        var incoming = t is SuperDropIncoming;
        var peer = Plain(t.Peer.Name);
        var outcome = t switch
        {
            SuperDropIncoming { State: SuperDropIncomingState.Saved } => SuperDropOutcome.Received,
            SuperDropOutgoing { State: SuperDropOutgoingState.Sent } => SuperDropOutcome.Sent,
            SuperDropIncoming { State: SuperDropIncomingState.Declined } or SuperDropOutgoing { State: SuperDropOutgoingState.Declined } => SuperDropOutcome.Declined,
            SuperDropIncoming { State: SuperDropIncomingState.TimedOut } or SuperDropOutgoing { State: SuperDropOutgoingState.NoAnswer } => SuperDropOutcome.NoAnswer,
            SuperDropIncoming { State: SuperDropIncomingState.Cancelled } or SuperDropOutgoing { State: SuperDropOutgoingState.Cancelled } => SuperDropOutcome.Cancelled,
            _ => SuperDropOutcome.Failed,
        };
        var names = t switch
        {
            SuperDropIncoming { Offer: { } offer } => SuperDropOfferText.TopNames(offer).Select(n => n.Name).ToList(),
            SuperDropOutgoing o => o.Sources.Select(p => Path.GetFileName(p.TrimEnd('\\', '/'))).ToList(),
            _ => [],
        };
        IEnumerable<string> paths = t switch { SuperDropIncoming i => i.SavedPaths, SuperDropOutgoing o => o.Sources, _ => [] };
        Log.Write(incoming ? "received" : "sent", t.Peer.Id.Short, outcome.ToString());
        history.Record(new SuperDropHistoryEntry(t.TransferId, DateTimeOffset.UtcNow, incoming ? SuperDropDirection.Received : SuperDropDirection.Sent, outcome,
            t.Peer.Id.Text, peer, names, t.TotalBytes > 0 ? t.TotalBytes : t.Offer?.Size ?? 0,
            outcome == SuperDropOutcome.Failed ? EndSentence(t, peer) : null, paths));
        HistoryChanged?.Invoke();
    }

    public event Action? HistoryChanged;
    public SuperDropHistoryStore? History => history ??= new SuperDropHistoryStore(new SuperDropSettingsFiles(services.Environment.UserData), isApp: true);

    // ---- answering

    /// <summary>The one way a question is answered (the card, the toast, a test): the first answer counts.</summary>
    public bool Answer(SuperDropIncoming incoming, SuperDropAnswer answer, SuperDropAnswerRoute route)
    {
        var counted = engine?.Answer(incoming.TransferId, answer, route) ?? false;
        Answers++;
        Log.Write("answer", incoming.Peer.Id.Short, route.ToString().ToLowerInvariant() + " " + answer.ToString().ToLowerInvariant());
        AnswerLog.Add(new { transferId = incoming.TransferId, via = route.ToString().ToLowerInvariant(), outcome = answer.ToString().ToLowerInvariant(), counted });
        Sync(incoming);
        return counted;
    }

    public bool Answer(string transferId, SuperDropAnswer answer, SuperDropAnswerRoute route) =>
        engine?.Incoming.FirstOrDefault(i => i.TransferId == transferId) is { } incoming && Answer(incoming, answer, route);

    public IReadOnlyList<SuperDropIncoming> OpenQuestions =>
        engine?.Incoming.Where(i => i.State == SuperDropIncomingState.Asking && i.Question.IsOpen).ToList() ?? [];

    /// <summary>The pairings this PC began (a "Trust…", or the code of a file it sent) that still wait for the two presses.</summary>
    public IReadOnlyList<SuperDropPairingInfo> OutgoingPairings =>
        engine?.Pairings.Where(p => !p.Incoming && p.Result is null && p.Code is not null).ToList() ?? [];

    public IReadOnlyList<SuperDropPairingInfo> OpenPairingRequests =>
        engine?.Pairings.Where(p => p.Alone && p.Incoming && p.Result is null).ToList() ?? [];

    // ---- sending

    public SuperDropOutgoing? Send(SuperDropId to, IReadOnlyList<string> paths)
    {
        if (engine is null || paths.Count == 0) return null;
        // a computer seen only through others is asked through them (NB16); everyone else is sent to over the network as ever
        var far = SuperDropService.For(services).Peer(to) is { ReachedThrough: not null };
        var outgoing = engine.Send(to, paths, far ? SuperDropPassOnCenter.For(services).GateFor(to) : null);
        Watching(outgoing);
        Sync(outgoing);
        return outgoing;
    }

    public void CancelTransfer(string transferId) => engine?.Cancel(transferId);

    // ---- showing things

    public void ShowInExplorer(IReadOnlyList<string> paths)
    {
        if (paths.Count == 0 || Front is not { } window) return;
        var folder = PathUtil.Parent(paths[0]);
        var pane = window.Model.ActivePane;
        if (window.Host is { } host && !PathUtil.Same(pane.Path, folder)) host.OpenTab(folder, window);
        _ = SelectArrivalsAsync(paths);
    }

    private async Task ShowNamesAsync(SuperDropTransferBase t, SuperDropNamesReport names)
    {
        if (Front is not { } window) return;
        await SuperDropNamesDialog.ShowAsync(window, t, names);
    }
}

/// <summary>Nothing shows a question outside the window until the notifications feature (w_46) replaces it.</summary>
internal sealed class SuperDropNoNotifier : ISuperDropNotifier
{
    public string Name => "none";
    public void Question(SuperDropIncoming incoming, string? code) { }
    public void Remove(string transferId) { }
    public void Outcome(SuperDropIncoming incoming, string title, string detail, string? showPath) { }
    public void Receiving(SuperDropIncoming incoming) { }
}

internal static class SuperDropStateWords
{
    /// <summary>The state in one lower-case word, for the row's wording and the test state.</summary>
    public static string State(this SuperDropTransferBase t) => t switch
    {
        SuperDropIncoming i => i.State.ToString().ToLowerInvariant(),
        SuperDropOutgoing o => o.State.ToString().ToLowerInvariant(),
        _ => "",
    };
}
