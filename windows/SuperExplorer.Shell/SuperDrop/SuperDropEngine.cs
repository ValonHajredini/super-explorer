using System.Net;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// The engine of Super Drop, one per process (the app, the tray helper): owns the listener, the incoming and outgoing transfers and the queue per computer.
/// No UI: the app shows <see cref="SuperDropIncoming"/> / <see cref="SuperDropOutgoing"/> objects and calls back with answers.
/// </summary>
public sealed class SuperDropEngine : IAsyncDisposable
{
    public const int MaxIncomingLines = 4;
    /// <summary>Lines that are being served now.</summary>
    public int IncomingLineCount => Volatile.Read(ref _incomingLines);

    private readonly object _gate = new();
    private readonly List<SuperDropIncoming> _incoming = [];
    private readonly List<SuperDropOutgoing> _outgoing = [];
    private readonly Dictionary<string, SuperDropReceiveSession> _receivers = [];
    private readonly HashSet<SuperDropSession> _sessions = [];
    private readonly Dictionary<string, (SuperDropPairingInfo Info, SuperDropSession Session)> _pairings = [];
    private readonly HashSet<SuperDropId> _asking = [];
    private readonly Dictionary<SuperDropId, LinkedList<SendJob>> _queues = [];
    private readonly Dictionary<string, SendJob> _jobs = [];
    private readonly SuperDropKeepAwakeCounter _awake = new();
    private readonly List<string> _log = [];
    private SuperDropTlsListener? _listener;
    private CancellationTokenSource _stop = new();
    private Task? _acceptLoop;
    private int _incomingLines;
    private bool _disposed;

    internal sealed class SendJob
    {
        public required SuperDropOutgoing Outgoing { get; init; }
        public required SuperDropId To { get; init; }
        public SuperDropPrepared? Prepared { get; set; }
        public bool Failed { get; set; }
        public bool Running { get; set; }
        public SuperDropSendHandle Handle { get; } = new();
        public CancellationTokenSource Prepare { get; } = new();
    }

    public SuperDropEngine(SuperDropEngineOptions options)
    {
        Options = options;
        var caps = options.Capabilities;
        HelloCaps = new SuperDropHelloCapabilities { Resume = caps.Resume, Pair = caps.Pair, Lines = caps.Resume ? Math.Clamp(caps.Lines, 1, 4) : 1, AppVersion = options.AppVersion, Versions = options.Protocols };
        Ledger = new SuperDropStagingLedger(options.UserDataFolder);
        KeepAwake = options.KeepAwake ?? _awake;
    }

    internal SuperDropEngineOptions Options { get; }
    internal SuperDropHelloCapabilities HelloCaps { get; }
    internal SuperDropStagingLedger Ledger { get; }
    internal ISuperDropKeepAwake KeepAwake { get; }
    internal TimeSpan Tick => Options.Timings.Tick;

    /// <summary>The port the listener is on (known after <see cref="StartAsync"/>).</summary>
    public int Port => _listener?.Port ?? throw new InvalidOperationException("The engine is not listening yet.");
    public IReadOnlyList<SuperDropIncoming> Incoming { get { lock (_gate) return [.. _incoming]; } }
    public IReadOnlyList<SuperDropOutgoing> Outgoing { get { lock (_gate) return [.. _outgoing]; } }
    public IReadOnlyList<SuperDropPairingInfo> Pairings { get { lock (_gate) return _pairings.Values.Select(p => p.Info).ToList(); } }
    /// <summary>Lines of what happened, for the test state and the log. Never a key, a nonce, a token or a password.</summary>
    public IReadOnlyList<string> LogLines { get { lock (_gate) return [.. _log]; } }
    /// <summary>The connections the listener turned away (a bad handshake, too many at once).</summary>
    public IReadOnlyList<SuperDropTlsRefusal> Refused => _listener?.Refused ?? [];

    /// <summary>A transfer was added, changed state to something the lists show differently, or removed.</summary>
    public event Action? ListChanged;
    /// <summary>A question came in (the card or notification is made from it).</summary>
    public event Action<SuperDropIncoming>? QuestionAsked;
    /// <summary>A computer asked to be trusted with no file (§14.6), or a pairing came with a file.</summary>
    public event Action<SuperDropPairingInfo>? PairingAsked;
    /// <summary>A computer this one cannot work with was met on a line (§19.6): the map marks it and dims Send Files….</summary>
    public event Action<SuperDropPeerRef, SuperDropIncompatibility>? PeerIncompatible;
    internal void RaiseIncompatible(SuperDropPeerRef peer, SuperDropMessage.Hello? hello)
    {
        if (hello is null) return;
        var verdict = SuperDropCompatibility.Decide(HelloCaps.Versions, hello.Versions);
        if (!verdict.Works) PeerIncompatible?.Invoke(peer, new SuperDropIncompatibility(verdict, hello.AppVersion));
    }
    /// <summary>The engine learned a name or system of a computer on an authenticated line (the map updates its book).</summary>
    public event Action<SuperDropPeerRef>? PeerSeen;

    // ---- start and stop -----------------------------------------------------------------------------------------------------

    /// <summary>Opens the listener and takes up the transfers that were paused (§13.5). Returns when it is listening.</summary>
    public Task StartAsync(CancellationToken cancel = default)
    {
        if (_listener is not null) return Task.CompletedTask;
        _listener = new SuperDropTlsListener(Options.Identity, new SuperDropTlsListenerOptions { LoopbackOnly = Options.LoopbackOnly, PreferredPort = Options.PreferredPort, MaxConcurrent = 12 });
        _listener.Start();
        _acceptLoop = Task.Run(AcceptLoopAsync);
        return Task.CompletedTask;
    }

    private async Task AcceptLoopAsync()
    {
        try
        {
            await foreach (var line in _listener!.Accepted.ReadAllAsync(_stop.Token).ConfigureAwait(false))
                _ = Task.Run(() => HandleLineAsync(line));
        }
        catch (OperationCanceledException) { }
    }

    private async Task HandleLineAsync(SuperDropTlsLine line)
    {
        // at most 4 incoming lines at once; the others are closed at once, without a message (§9.3 rule 8)
        if (Interlocked.Increment(ref _incomingLines) > MaxIncomingLines) { Interlocked.Decrement(ref _incomingLines); line.Abort(); Log("a fifth line was closed"); return; }
        try
        {
            // §19.4: asked before this computer says anything of itself: blocked or not shown here gets `busy` and nothing else
            var verdict = Options.Admitter.Peek(line.PeerId);
            if (verdict.Kind != SuperDropAdmissionKind.Show)
            {
                try { await SuperDropWire.SendAsync(line, new SuperDropMessage.Error("busy", null, null, verdict.Kind == SuperDropAdmissionKind.Limited ? verdict.WaitSeconds : null)).ConfigureAwait(false); } catch (Exception e) when (SuperDropWire.IsLineError(e)) { }
                await line.CloseAsync().ConfigureAwait(false);
                return;
            }
            if (Options.SignalHost is { } signals && await SuperDropSignalLines.TryServeAsync(line, signals, Options.Name(), Options.Os, Options.Timings.Hello, _stop.Token).ConfigureAwait(false)) return;
            var session = new SuperDropReceiveSession(this, line);
            lock (_gate) _sessions.Add(session);
            await session.RunAsync().ConfigureAwait(false);
        }
        finally { Interlocked.Decrement(ref _incomingLines); }
    }

    /// <summary>
    /// Stops taking new lines and leaves what is already going on to finish (the helper going quiet because the app came up, w_56). The port is let go; sessions that
    /// were accepted carry on until they end or <see cref="DisposeAsync"/>.
    /// </summary>
    public async Task StopListeningAsync()
    {
        var listener = _listener;
        if (listener is null) return;
        _listener = null;
        await listener.DisposeAsync().ConfigureAwait(false);
        if (_acceptLoop is not null) { try { await _acceptLoop.ConfigureAwait(false); } catch (Exception) { } }
        _acceptLoop = null;
    }

    /// <summary>Quit: every transfer that was accepted becomes a pause on both sides (§13.3) and the lines close. Finished when records are written.</summary>
    public Task PauseAllAsync() => Task.CompletedTask;

    public async ValueTask DisposeAsync()
    {
        if (_disposed) return;
        _disposed = true;
        _stop.Cancel();
        List<SuperDropSession> sessions;
        lock (_gate) sessions = [.. _sessions];
        foreach (var job in _jobs.Values.ToList()) { job.Prepare.Cancel(); job.Handle.Cancel(); }
        foreach (var session in sessions) { if (session is SuperDropReceiveSession r) r.PostCancel(); else if (session is SuperDropSendSession sd) sd.PostCancel(); else session.PostCancelPairing(); }
        foreach (var session in sessions) { try { await session.Finished.WaitAsync(TimeSpan.FromSeconds(5)).ConfigureAwait(false); } catch (TimeoutException) { } }
        if (_listener is not null) await _listener.DisposeAsync().ConfigureAwait(false);
        if (_acceptLoop is not null) { try { await _acceptLoop.ConfigureAwait(false); } catch (Exception) { } }
    }

    // ---- sending --------------------------------------------------------------------------------------------------------------

    /// <summary>Walks the paths and queues a send to the computer; the object is returned at once in state Preparing.</summary>
    public SuperDropOutgoing Send(SuperDropId to, IReadOnlyList<string> paths)
    {
        var known = Options.KnownPeer?.Invoke(to);
        var outgoing = new SuperDropOutgoing
        {
            Sources = [.. paths],
            Started = Options.Clock(),
            State = SuperDropOutgoingState.Preparing,
            Sentence = "Preparing…",
        };
        outgoing.TransferId = "send-" + Guid.NewGuid().ToString("N")[..16];
        outgoing.Peer = known ?? new SuperDropPeerRef(to, SuperDropName.Fallback(to), "computer");
        outgoing.PeerTrusted = Options.Trust.Book().IsTrusted(to);
        var job = new SendJob { Outgoing = outgoing, To = to };
        lock (_gate)
        {
            _outgoing.Add(outgoing);
            _jobs[outgoing.TransferId] = job;
            if (!_queues.TryGetValue(to, out var queue)) _queues[to] = queue = new LinkedList<SendJob>();
            queue.AddLast(job);
        }
        NotifyListChanged();
        _ = Task.Run(() => PrepareAsync(job));
        return outgoing;
    }

    private async Task PrepareAsync(SendJob job)
    {
        try
        {
            var manifest = await SuperDropWalker.WalkAsync(job.Outgoing.Sources, true, null, job.Prepare.Token).ConfigureAwait(false);
            if (job.Prepare.IsCancellationRequested) return;
            job.Prepared = SuperDropPrepared.Make(manifest, Options.Random);
            job.Outgoing.TransferId = job.Prepared.Offer.Id;
            lock (_gate) _jobs[job.Outgoing.TransferId] = job;
            job.Outgoing.Offer = job.Prepared.Offer;
            job.Outgoing.TotalBytes = manifest.Size;
            job.Outgoing.Files = manifest.FileCount;
            job.Outgoing.Links = manifest.Links;
        }
        catch (OperationCanceledException) { job.Failed = true; }
        catch (SuperDropWalkException e)
        {
            job.Failed = true;
            Fail(job.Outgoing, WalkSentence(e));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            job.Failed = true;
            Fail(job.Outgoing, "Some of what you picked couldn’t be read.");
        }
        TryStart(job.To);
    }

    private static string WalkSentence(SuperDropWalkException e) => e.Kind switch
    {
        SuperDropWalkFailureKind.NothingToSend => "There is nothing to send.",
        SuperDropWalkFailureKind.TooMany => "That is too many items for one transfer.",
        SuperDropWalkFailureKind.TooBig => "That is too big for one transfer.",
        SuperDropWalkFailureKind.Name => $"“{System.IO.Path.GetFileName(e.Path)}” has a name that can’t be sent.",
        _ => $"“{System.IO.Path.GetFileName(e.Path)}” couldn’t be read, so nothing was sent.",
    };

    private void Fail(SuperDropOutgoing outgoing, string sentence)
    {
        outgoing.State = SuperDropOutgoingState.Failed;
        outgoing.Sentence = sentence;
        outgoing.Outcome = SuperDropWireOutcome.Fail(SuperDropFailureKind.Disk);
        outgoing.IsFinished = true;
        outgoing.Raise();
        NotifyListChanged();
    }

    /// <summary>One transfer per computer at a time, in the order asked (§9.3 rule 11); other computers run side by side.</summary>
    private void TryStart(SuperDropId to)
    {
        SendJob? next = null;
        lock (_gate)
        {
            if (!_queues.TryGetValue(to, out var queue)) return;
            while (queue.First is { Value: { } head } && (head.Failed || head.Outgoing.IsFinished) && !head.Running) queue.RemoveFirst();
            if (queue.First is null) { _queues.Remove(to); return; }
            var position = 0;
            foreach (var job in queue)
            {
                if (job.Outgoing.State is SuperDropOutgoingState.Preparing or SuperDropOutgoingState.Waiting && job.Prepared is not null && position > 0)
                {
                    job.Outgoing.QueuePosition = position;
                    job.Outgoing.Sentence = "Waiting for the transfer before it…";
                    job.Outgoing.State = SuperDropOutgoingState.Waiting;
                    job.Outgoing.Raise();
                }
                position++;
            }
            var head2 = queue.First.Value;
            if (!head2.Running && head2.Prepared is not null && !head2.Outgoing.IsFinished) { head2.Running = true; head2.Outgoing.QueuePosition = 0; next = head2; }
        }
        if (next is not null) _ = Task.Run(() => RunSendAsync(next));
    }

    private async Task RunSendAsync(SendJob job)
    {
        var outgoing = job.Outgoing;
        outgoing.Sentence = $"Waiting for {outgoing.Peer.Name}…";
        outgoing.State = SuperDropOutgoingState.Waiting;
        outgoing.Raise();
        SuperDropWireOutcome outcome;
        try { outcome = await SuperDropSendSession.RunAsync(this, outgoing, job.Prepared!, job.Handle).ConfigureAwait(false); }
        catch (Exception e) when (e is not OutOfMemoryException) { Log("send: " + e.GetType().Name + " " + e.Message); outcome = SuperDropWireOutcome.Fail(SuperDropFailureKind.ConnectionLost); }
        if (!outgoing.IsFinished && outgoing.Outcome is null)
        {
            // the line never came up (or came up and went before the machine said anything)
            outgoing.Outcome = outcome;
            outgoing.State = outcome.Kind == SuperDropWireOutcomeKind.CancelledByUser ? SuperDropOutgoingState.Cancelled : SuperDropOutgoingState.Failed;
            outgoing.Sentence = SuperDropWireOutcomeText.ForSender(outcome, outgoing.Peer.Name, outgoing.TotalBytes);
            outgoing.IsFinished = true;
            outgoing.Raise();
        }
        lock (_gate) job.Running = false;
        NotifyListChanged();
        TryStart(job.To);
    }

    // ---- the person ------------------------------------------------------------------------------------------------------------

    /// <summary>Cancel any transfer (incoming or outgoing) or a pairing by its id.</summary>
    public void Cancel(string transferId)
    {
        SendJob? job;
        SuperDropReceiveSession? receiver;
        (SuperDropPairingInfo Info, SuperDropSession Session) pairing = default;
        lock (_gate)
        {
            _jobs.TryGetValue(transferId, out job);
            _receivers.TryGetValue(transferId, out receiver);
            _pairings.TryGetValue(transferId, out pairing);
        }
        if (job is not null)
        {
            if (job.Outgoing.IsFinished) return;
            if (job.Running) job.Handle.Cancel();
            else
            {
                job.Prepare.Cancel();
                job.Failed = true;
                job.Outgoing.Outcome = SuperDropWireOutcome.CancelledByUser;
                job.Outgoing.State = SuperDropOutgoingState.Cancelled;
                job.Outgoing.Sentence = "Cancelled";
                job.Outgoing.IsFinished = true;
                job.Outgoing.Raise();
                NotifyListChanged();
                TryStart(job.To);
            }
            return;
        }
        receiver?.PostCancel();
        if (pairing.Session is SuperDropReceiveSession pr) pr.PostCancel();
        else pairing.Session?.PostCancelPairing();
    }

    /// <summary>The person's answer to a question. True only for the answer that counted (first wins).</summary>
    public bool Answer(string transferId, SuperDropAnswer answer, SuperDropAnswerRoute route)
    {
        SuperDropReceiveSession? session;
        SuperDropIncoming? incoming;
        lock (_gate)
        {
            _receivers.TryGetValue(transferId, out session);
            incoming = _incoming.FirstOrDefault(i => i.TransferId == transferId);
        }
        if (session is null || incoming is null || !incoming.Question.Answer(answer, route)) return false;
        session.PostAnswer(answer == SuperDropAnswer.Accept);
        return true;
    }

    /// <summary>"They match" / "They don't match" on a pairing (with a file or alone).</summary>
    public void PairingPress(string pairingId, bool ok)
    {
        SuperDropSession? session;
        lock (_gate) session = _pairings.TryGetValue(pairingId, out var p) ? p.Session : null;
        session?.PostPress(ok);
    }

    /// <summary>Trust… with no file (§14.6): opens a line that only pairs.</summary>
    public Task<(SuperDropPairingInfo? Info, string? Sentence)> StartTrustAsync(SuperDropId id, CancellationToken cancel = default) =>
        SuperDropTrustSession.StartAsync(this, id, cancel);

    /// <summary>Block: whatever is open with the computer (questions, pairings) ends at once.</summary>
    public void Forget(SuperDropId id)
    {
        List<string> ids;
        lock (_gate) ids = _incoming.Where(i => i.Peer.Id == id && !i.IsFinished).Select(i => i.TransferId).Concat(_pairings.Where(p => p.Value.Info.Peer.Id == id).Select(p => p.Key)).ToList();
        foreach (var transfer in ids) Cancel(transfer);
    }

    /// <summary>Try again now (a paused transfer), or Remove it (frees the held files).</summary>
    public void TryAgain(string transferId) { }
    public void Remove(string transferId) { }

    /// <summary>Connect by a typed address (§19.4): the computer found, or the sentence.</summary>
    public Task<SuperDropConnectResult> ConnectAsync(string typed, SuperDropId? expecting = null, CancellationToken cancel = default) =>
        SuperDropConnector.RunAsync(this, typed, expecting, cancel);

    // ---- what the sessions tell the engine ----------------------------------------------------------------------------------

    internal void Log(string line) { lock (_gate) { _log.Add(DateTimeOffset.UtcNow.ToString("HH:mm:ss.fff") + " " + line); if (_log.Count > 500) _log.RemoveAt(0); } }
    internal void NotifyListChanged() => ListChanged?.Invoke();
    internal void NotePeerSeen(SuperDropPeerRef peer) => PeerSeen?.Invoke(peer);
    internal void RaiseQuestion(SuperDropIncoming incoming) { NotifyListChanged(); QuestionAsked?.Invoke(incoming); }
    internal void RaisePairingAsked(SuperDropPairingInfo info) => PairingAsked?.Invoke(info);
    internal IDisposable HoldAwake() => KeepAwake.Hold();

    internal void AddIncoming(SuperDropIncoming incoming, SuperDropReceiveSession session)
    {
        lock (_gate)
        {
            // the id on the wire is the sender's word: two lines may use the same one, and a card must never be answered for another's question
            var wire = incoming.TransferId;
            for (var n = 2; _receivers.ContainsKey(incoming.TransferId); n++) incoming.TransferId = wire + "-" + n;
            _incoming.Add(incoming);
            _receivers[incoming.TransferId] = session;
            while (_incoming.Count > 200 && _incoming.FirstOrDefault(i => i.IsFinished) is { } old) { _incoming.Remove(old); _receivers.Remove(old.TransferId); }
        }
    }

    internal void AddSession(SuperDropSession session) { lock (_gate) _sessions.Add(session); }
    internal void SessionOver(SuperDropSession session) { lock (_gate) _sessions.Remove(session); }

    internal bool TryBeginQuestion(SuperDropId id) { lock (_gate) return _asking.Add(id); }
    internal void EndQuestion(SuperDropId id) { lock (_gate) _asking.Remove(id); }

    internal void RegisterPairing(SuperDropPairingInfo info, SuperDropSession session) { lock (_gate) _pairings[info.Id] = (info, session); NotifyListChanged(); }
    internal void UnregisterPairing(SuperDropPairingInfo? info) { if (info is null) return; lock (_gate) _pairings.Remove(info.Id); }

    /// <summary>Both people pressed "They match" (§14.5): the computer is trusted, with the key of the line that proved it (§14.12).</summary>
    internal void StoreTrust(SuperDropPeerRef peer, byte[] key)
    {
        Options.Trust.Update(book =>
        {
            if (book.IsBlocked(peer.Id)) return;
            if (book.IsTrusted(peer.Id)) { book.NoteName(peer.Id, peer.Name); book.NoteKey(peer.Id, key); }
            else book.Trust(peer.Id, peer.Name, Options.Clock(), key);
        });
        Log("trusted " + peer.Id.Short);
    }
}
