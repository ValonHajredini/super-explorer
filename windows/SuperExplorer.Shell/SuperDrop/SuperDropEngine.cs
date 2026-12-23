using System.Net;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// The engine of Super Drop, one per process (the app, the tray helper): owns the listener, the incoming and outgoing transfers and the queue per computer.
/// No UI: the app shows <see cref="SuperDropIncoming"/> / <see cref="SuperDropOutgoing"/> objects and calls back with answers.
/// </summary>
/// <summary>What a passed-on question came to: a ticket and the roads to connect over, or the end (declined, no road, no answer) with its sentence.</summary>
public sealed record SuperDropSendGateResult(string? Ticket, IReadOnlyList<SuperDropEndpoint>? Endpoints, SuperDropOutgoingState? EndState = null, string? Sentence = null);

/// <summary>Asked by a send to a computer that is not on the network (NB16), after the offer is made and before any line is opened.</summary>
public delegate Task<SuperDropSendGateResult> SuperDropSendGate(SuperDropOutgoing outgoing, SuperDropMessage.Offer offer, CancellationToken cancel);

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
        /// <summary>Accepted (or at least offered) and then the line broke: it waits to be continued (§13).</summary>
        public bool Paused { get; set; }
        public SuperDropSavedSend? Saved { get; set; }
        public DateTimeOffset NextAttempt { get; set; }
        public DateTimeOffset LastAttempt { get; set; }
        public DateTimeOffset Contact { get; set; }
        public int Attempt { get; set; }
        public SuperDropSendHandle Handle { get; } = new();
        /// <summary>NB16: the question to a far computer, asked once the offer is made; null = an ordinary send.</summary>
        public SuperDropSendGate? Gate { get; init; }
        public CancellationTokenSource Prepare { get; } = new();
    }

    public SuperDropEngine(SuperDropEngineOptions options)
    {
        Options = options;
        var caps = options.Capabilities;
        HelloCaps = new SuperDropHelloCapabilities { Resume = caps.Resume, Pair = caps.Pair, Lines = caps.Resume ? Math.Clamp(caps.Lines, 1, 4) : 1, AppVersion = options.AppVersion, Versions = options.Protocols };
        Ledger = new SuperDropStagingLedger(options.UserDataFolder);
        Records = new SuperDropOutgoingRecords(options.UserDataFolder);
        FinishedStore = new SuperDropFinishedStore(options.UserDataFolder);
        Book.RestoreFinished(FinishedStore.Read());
        KeepAwake = options.KeepAwake ?? _awake;
        if (options.AnswerUnknownResumeAsLater) Book.AnswerUnknownAsLater();
    }

    internal SuperDropEngineOptions Options { get; }
    internal SuperDropHelloCapabilities HelloCaps { get; }
    internal SuperDropStagingLedger Ledger { get; }
    internal SuperDropOutgoingRecords Records { get; }
    internal SuperDropFinishedStore FinishedStore { get; }
    /// <summary>Who may continue which transfer this computer holds (§13.4 rule 1).</summary>
    internal SuperDropReceiveBook<SuperDropReceiveHold> Book { get; } = new();
    private readonly Dictionary<string, SuperDropReceiveHold> _holds = [];
    private Task? _ticker;
    /// <summary>A crash was simulated: nothing is written, removed or answered any more (what the disk holds is what a killed process leaves).</summary>
    internal volatile bool Crashed;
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
        if (!verdict.Works) { try { PeerIncompatible?.Invoke(peer, new SuperDropIncompatibility(verdict, hello.AppVersion)); } catch (Exception e) { Log("a PeerIncompatible handler threw: " + e.GetType().Name); } }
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
        LoadHolds();
        LoadSendRecords();
        _ticker = Task.Run(TickerAsync);
        return Task.CompletedTask;
    }

    /// <summary>
    /// Moves the listener to <paramref name="port"/> when that port is free and no line is open on the old one (§19.3: a computer that shows itself should be on the default port
    /// once it can). Returns true when it moved; false = not now (a line is open, the port is taken, not started): ask again at the next chance. Lines this PC opened itself
    /// are not affected: only incoming ones are on the listener.
    /// </summary>
    public async Task<bool> MoveListenerAsync(int port)
    {
        var old = _listener;
        if (old is null || _disposed || old.Port == port || IncomingLineCount > 0) return false;
        SuperDropTlsListener next;
        try { next = new SuperDropTlsListener(Options.Identity, new SuperDropTlsListenerOptions { LoopbackOnly = Options.LoopbackOnly, PreferredPort = port, MaxConcurrent = 12 }); }
        catch (System.Net.Sockets.SocketException) { return false; }
        if (next.Port != port || IncomingLineCount > 0) { await next.DisposeAsync(); return false; }
        next.Start();
        _listener = next;
        await old.DisposeAsync(); // its accept loop ends with it
        _acceptLoop = Task.Run(AcceptLoopAsync);
        Log("the listener moved to the default port");
        return true;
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
        catch (Exception e) when (e is not OperationCanceledException) { Log("a line ended with " + e.GetType().Name); line.Abort(); }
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
    public async Task PauseAllAsync()
    {
        List<SuperDropSession> sessions;
        lock (_gate) sessions = [.. _sessions];
        foreach (var session in sessions)
        {
            if (session is SuperDropReceiveSession r) r.PostBreak();
            else if (session is SuperDropSendSession sd) sd.PostBreak();
        }
        foreach (var session in sessions) { try { await session.Finished.WaitAsync(TimeSpan.FromSeconds(5)).ConfigureAwait(false); } catch (TimeoutException) { } }
    }

    /// <summary>For tests: the process is killed. Every line is dropped and every worker stops where it is; no record is written, no working folder is removed, nothing is answered. Then the engine is gone.</summary>
    public async Task CrashForTestAsync()
    {
        Crashed = true;
        _disposed = true;
        _stop.Cancel();
        List<SuperDropSession> sessions;
        lock (_gate) sessions = [.. _sessions];
        if (_listener is not null) await _listener.DisposeAsync().ConfigureAwait(false);
        foreach (var session in sessions) session.AbortLine();
        foreach (var session in sessions) { try { await session.Finished.WaitAsync(TimeSpan.FromSeconds(10)).ConfigureAwait(false); } catch (TimeoutException) { } }
    }

    public async ValueTask DisposeAsync()
    {
        if (_disposed) { return; }
        _disposed = true;
        await PauseAllAsync().ConfigureAwait(false); // quitting is a pause, never a cancel (§13.3)
        _stop.Cancel();
        if (_ticker is not null) { try { await _ticker.ConfigureAwait(false); } catch (Exception) { } }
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
    public SuperDropOutgoing Send(SuperDropId to, IReadOnlyList<string> paths, SuperDropSendGate? gate = null)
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
        var job = new SendJob { Outgoing = outgoing, To = to, Gate = gate };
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
            while (queue.First is { Value: { } head } && (head.Failed || head.Outgoing.IsFinished || head.Paused) && !head.Running) queue.RemoveFirst();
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

    private readonly Dictionary<SuperDropId, IReadOnlyList<SuperDropEndpoint>> _extraEndpoints = [];

    /// <summary>The roads to a computer: the ones a passed-on answer named (NB16), else the map's.</summary>
    internal IReadOnlyList<SuperDropEndpoint> EndpointsFor(SuperDropId id)
    {
        lock (_gate) if (_extraEndpoints.TryGetValue(id, out var extra)) return extra;
        return Options.Endpoints(id);
    }

    private async Task RunSendAsync(SendJob job)
    {
        var outgoing = job.Outgoing;
        outgoing.Sentence = $"Waiting for {outgoing.Peer.Name}…";
        outgoing.State = SuperDropOutgoingState.Waiting;
        outgoing.Raise();
        SuperDropWireOutcome outcome;
        try
        {
            if (job.Gate is { } gate)
            {
                // NB16 (§23.8): the computer is not on this network, so the question went out through others; the answer decides whether (and over which road) the files go
                var answer = await gate(outgoing, job.Prepared!.Offer, job.Handle.Token).ConfigureAwait(false);
                if (answer.Ticket is null || answer.Endpoints is not { Count: > 0 })
                {
                    outgoing.Outcome = SuperDropWireOutcome.Fail(SuperDropFailureKind.ConnectionLost);
                    outgoing.State = answer.EndState ?? SuperDropOutgoingState.Failed;
                    outgoing.Sentence = answer.Sentence ?? "Nothing was sent.";
                    outgoing.IsFinished = true;
                    outgoing.Raise();
                    lock (_gate) job.Running = false;
                    NotifyListChanged();
                    TryStart(job.To);
                    return;
                }
                job.Prepared = job.Prepared with { Offer = job.Prepared.Offer with { Ticket = answer.Ticket } };
                lock (_gate) _extraEndpoints[job.To] = answer.Endpoints;
            }
            outcome = await SuperDropSendSession.RunAsync(this, outgoing, job.Prepared!, job.Handle).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (job.Handle.Cancelled) { outcome = SuperDropWireOutcome.CancelledByUser; }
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

    // ---- going on after a pause (§13.7) -------------------------------------------------------------------------------------------

    internal bool OnOfferSent(SuperDropOutgoing outgoing, SuperDropPrepared prepared)
    {
        SendJob? job;
        lock (_gate) _jobs.TryGetValue(outgoing.TransferId, out job);
        if (job is null) return false;
        try
        {
            job.Saved = SuperDropSavedSend.From(prepared, outgoing.Peer.Id, outgoing.Peer.Name, outgoing.Peer.Os, outgoing.Sources, Options.Clock());
            job.Contact = Options.Clock();
            Records.Save(job.Saved);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Log("record: " + e.Message); return false; }
    }

    private SendJob? JobOf(SuperDropOutgoing outgoing) { lock (_gate) return _jobs.GetValueOrDefault(outgoing.TransferId); }

    internal void OnSendAccepted(SuperDropOutgoing outgoing)
    {
        if (JobOf(outgoing) is not { Saved: { } saved }) return;
        saved.Accepted = true;
        try { Records.Save(saved); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    internal void NoteSendContact(SuperDropOutgoing outgoing)
    {
        outgoing.LastContact = Options.Clock();
        if (JobOf(outgoing) is { } job) job.Contact = outgoing.LastContact.Value;
    }

    internal void OnSendPaused(SuperDropOutgoing outgoing)
    {
        if (JobOf(outgoing) is not { } job) return;
        lock (_gate) job.Paused = true;
        outgoing.Attempts = job.Attempt;
        if (job.Saved is { } saved)
        {
            saved.Bytes = outgoing.Bytes;
            saved.Contact = job.Contact.ToUnixTimeMilliseconds() / 1000.0;
            try { Records.Save(saved); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
        job.NextAttempt = Options.Clock() + Options.Timings.RetryDelay(job.Attempt);
    }

    internal void OnSendEnded(SuperDropOutgoing outgoing)
    {
        Records.Delete(outgoing.TransferId);
        if (JobOf(outgoing) is { } job) lock (_gate) job.Paused = false;
    }

    private async Task TickerAsync()
    {
        try
        {
            while (!_stop.IsCancellationRequested)
            {
                await Task.Delay(Options.Timings.Tick < TimeSpan.FromMilliseconds(250) ? TimeSpan.FromMilliseconds(250) : Options.Timings.Tick, _stop.Token).ConfigureAwait(false);
                var now = Options.Clock();
                List<SendJob> jobs;
                List<SuperDropReceiveHold> holds;
                lock (_gate) { jobs = _jobs.Values.Distinct().Where(j => j.Paused && !j.Outgoing.IsFinished).ToList(); holds = _holds.Values.Where(h => h.Owner is null && !h.Incoming.IsFinished).ToList(); }
                foreach (var job in jobs)
                {
                    if (job.Running) continue;
                    if (job.Outgoing.State == SuperDropOutgoingState.NoContact) continue;
                    if (now - job.Contact >= Options.Timings.ContactLimit)
                    {
                        job.Outgoing.State = SuperDropOutgoingState.NoContact;
                        job.Outgoing.Sentence = SuperDropResumeText.NoContact(job.Outgoing.Peer.Name);
                        job.Outgoing.Raise();
                        NotifyListChanged();
                        continue;
                    }
                    if (now >= job.NextAttempt) TryResume(job);
                }
                foreach (var hold in holds)
                {
                    if (hold.Incoming.State == SuperDropIncomingState.NoContact || now - hold.Contact < Options.Timings.ContactLimit) continue;
                    hold.Incoming.State = SuperDropIncomingState.NoContact;
                    hold.Incoming.Sentence = SuperDropResumeText.NoContact(hold.Peer.Name);
                    hold.Incoming.Raise();
                    NotifyListChanged();
                }
            }
        }
        catch (OperationCanceledException) { }
    }

    private void TryResume(SendJob job)
    {
        lock (_gate)
        {
            if (!job.Paused || job.Running || job.Outgoing.IsFinished || job.Saved is null || _disposed) return;
            job.Running = true;
            job.LastAttempt = Options.Clock();
        }
        _ = Task.Run(() => ResumeAttemptAsync(job));
    }

    private async Task ResumeAttemptAsync(SendJob job)
    {
        var outgoing = job.Outgoing;
        outgoing.Attempts++;
        try
        {
            job.Prepared ??= await RebuildPreparedAsync(job).ConfigureAwait(false);
            if (job.Prepared is null)
            {
                Fail(outgoing, "A file of the transfer is not there any more, so it cannot go on.");
                lock (_gate) job.Paused = false;
                Records.Delete(outgoing.TransferId);
                return;
            }
            await SuperDropSendSession.RunResumeAsync(this, outgoing, job.Prepared, job.Saved!, job.Handle).ConfigureAwait(false);
        }
        catch (Exception e) when (e is not OutOfMemoryException) { Log("resume: " + e.GetType().Name + " " + e.Message); }
        lock (_gate) job.Running = false;
        if (!outgoing.IsFinished)
        {
            job.Attempt++;
            job.NextAttempt = Options.Clock() + Options.Timings.RetryDelay(job.Attempt);
            if (outgoing.State is not (SuperDropOutgoingState.Paused or SuperDropOutgoingState.NoContact)) { outgoing.State = SuperDropOutgoingState.Paused; outgoing.Sentence = SuperDropResumeText.Paused(outgoing.Peer.Name); outgoing.Raise(); }
        }
        else lock (_gate) job.Paused = false;
        NotifyListChanged();
    }

    /// <summary>After a restart the files are looked up again from the places the person picked; the list that was agreed comes from the record (§13.5, §13.6).</summary>
    private async Task<SuperDropPrepared?> RebuildPreparedAsync(SendJob job)
    {
        var saved = job.Saved!;
        try
        {
            var manifest = await SuperDropWalker.WalkAsync(saved.Sources, true, null, _stop.Token).ConfigureAwait(false);
            var offer = SuperDropMessages.Decode(System.Text.Encoding.UTF8.GetBytes(saved.Offer)).Message as SuperDropMessage.Offer;
            if (offer is null || offer.Id != saved.Id) return null;
            var parts = new List<SuperDropMessage.ListPart>();
            foreach (var text in saved.Parts)
                if (SuperDropMessages.Decode(System.Text.Encoding.UTF8.GetBytes(text)).Message is SuperDropMessage.ListPart part) parts.Add(part); else return null;
            return new SuperDropPrepared
            {
                Manifest = manifest, Offer = offer, Parts = parts,
                Shape = new SuperDropSendShape(saved.Entries.Select(e => e.IsFile).ToList(), saved.Entries.Select(e => e.IsFile ? e.Size : 0L).ToList()),
            };
        }
        catch (Exception e) when (e is SuperDropWalkException or IOException or UnauthorizedAccessException or OperationCanceledException) { return null; }
    }

    /// <summary>The computer was seen on the network again (§13.7): go on at once, never more often than every 5 seconds.</summary>
    public void PeerAppeared(SuperDropId id) => Hurry(j => j.To == id);
    /// <summary>Interfaces or addresses changed.</summary>
    public void NetworkChanged() => Hurry(_ => true);
    /// <summary>This computer woke from sleep.</summary>
    public void Woke() => Hurry(_ => true);

    private void Hurry(Func<SendJob, bool> which)
    {
        var now = Options.Clock();
        var floor = TimeSpan.FromSeconds(SuperDropResume.MinimumRetrySeconds);
        lock (_gate)
            foreach (var job in _jobs.Values.Distinct().Where(j => j.Paused && !j.Running && !j.Outgoing.IsFinished && which(j)))
                job.NextAttempt = job.LastAttempt + floor > now ? job.LastAttempt + floor : now;
    }

    // ---- the receiver's holds -----------------------------------------------------------------------------------------------------

    internal void AddHold(SuperDropReceiveHold hold)
    {
        lock (_gate) _holds[hold.Offer.Id] = hold;
        Book.Add(hold.Offer.Id, hold.Peer.Id, hold);
    }

    /// <summary>The transfer is over for good: saved (a late <c>resume</c> is answered <c>saved</c>) or gone.</summary>
    internal void EndHold(SuperDropReceiveHold hold, bool saved)
    {
        lock (_gate) _holds.Remove(hold.Offer.Id);
        if (saved) FinishedStore.Write(Book.MarkFinished(hold.Offer.Id, hold.Peer.Id));
        else Book.Remove(hold.Offer.Id);
    }

    private void LoadHolds()
    {
        Ledger.Sweep(TryLoadHold);
        // a folder of an earlier run of THIS process (a restart without a new process) is not swept as "alive": at start nothing of this engine is under way, so every folder in its ledger is old
        foreach (var holder in Ledger.Holders())
        {
            lock (_gate) if (_holds.Values.Any(h => PathUtil.Comparer.Equals(h.Holder, holder))) continue;
            if (TryLoadHold(holder)) continue;
            try { if (Directory.Exists(PathUtil.Extended(holder))) SuperDropDelete.Tree(holder); Ledger.Release(holder); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    private bool TryLoadHold(string holder)
    {
        var now = Options.Clock();
        {
            try
            {
                var (saved, progress) = SuperDropHolderRecords.Read(holder);
                if (!SuperDropResumeRules.Keeps(saved, progress, now) || saved is null || progress is null) return false;
                if (Directory.GetParent(PathUtil.Extended(holder))?.FullName is null) return false;
                var rebuilt = SuperDropResumeRules.Rebuild(saved, progress.Sizes, Options.ReceiveRules, saved.Destination.Length);
                if (rebuilt is null || !SuperDropId.TryParse(saved.Peer, out var peerId)) return false;
                var (offer, list) = rebuilt.Value;
                var peer = new SuperDropPeerRef(peerId, saved.PeerName, saved.PeerOs);
                var incoming = new SuperDropIncoming
                {
                    TransferId = saved.Id, Peer = peer, Question = new SuperDropQuestionState(true), State = SuperDropIncomingState.Paused,
                    Started = DateTimeOffset.FromUnixTimeMilliseconds((long)(saved.Created * 1000)),
                };
                incoming.Question.Answer(SuperDropAnswer.Accept, SuperDropAnswerRoute.Automatic);
                incoming.Offer = offer;
                incoming.TotalBytes = offer.Size;
                incoming.Files = offer.Count;
                incoming.Links = offer.Links;
                incoming.CanResume = true;
                incoming.DestinationFolder = saved.Destination;
                incoming.PeerTrusted = Options.Trust.Book().IsTrusted(peerId);
                var contact = DateTimeOffset.FromUnixTimeMilliseconds((long)(progress.Contact * 1000));
                incoming.LastContact = contact;
                var hold = new SuperDropReceiveHold
                {
                    Incoming = incoming, Peer = peer, Offer = offer, List = list, Destination = saved.Destination, Holder = holder, Writer = null,
                    Saved = saved, Progress = progress, Contact = contact,
                };
                var recon = SuperDropResumeRules.Reconcile(list, progress, planned => SuperDropReceiveSession.SizeOnDisk(holder, planned));
                incoming.Bytes = recon.Bytes;
                incoming.FilesDone = recon.FilesDone;
                var expired = now - contact >= Options.Timings.ContactLimit;
                incoming.State = expired ? SuperDropIncomingState.NoContact : SuperDropIncomingState.Paused;
                incoming.Sentence = expired ? SuperDropResumeText.NoContact(peer.Name) : SuperDropResumeText.Paused(peer.Name);
                AddIncoming(incoming, null);
                AddHold(hold);
                return true;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
        }
    }

    private void LoadSendRecords()
    {
        var now = Options.Clock();
        foreach (var saved in Records.All())
        {
            if (!SuperDropId.TryParse(saved.Peer, out var peerId)) continue;
            var contact = DateTimeOffset.FromUnixTimeMilliseconds((long)(saved.Contact * 1000));
            if (now - contact >= SuperDropResume.KeepLimit) { Records.Delete(saved.Id); continue; }
            var offer = SuperDropMessages.Decode(System.Text.Encoding.UTF8.GetBytes(saved.Offer)).Message as SuperDropMessage.Offer;
            if (offer is null) { Records.Delete(saved.Id); continue; }
            var outgoing = new SuperDropOutgoing
            {
                Sources = [.. saved.Sources], Started = DateTimeOffset.FromUnixTimeMilliseconds((long)(saved.Created * 1000)), State = SuperDropOutgoingState.Paused,
            };
            outgoing.TransferId = saved.Id;
            outgoing.Peer = Options.KnownPeer?.Invoke(peerId) ?? new SuperDropPeerRef(peerId, saved.PeerName, saved.PeerOs);
            outgoing.PeerTrusted = Options.Trust.Book().IsTrusted(peerId);
            outgoing.Offer = offer;
            outgoing.TotalBytes = offer.Size;
            outgoing.Files = offer.Count;
            outgoing.Bytes = saved.Bytes;
            outgoing.CanResume = true;
            outgoing.LastContact = contact;
            outgoing.Sentence = SuperDropResumeText.Paused(outgoing.Peer.Name);
            var job = new SendJob { Outgoing = outgoing, To = peerId, Saved = saved, Paused = true, Contact = contact, NextAttempt = now };
            lock (_gate) { _outgoing.Add(outgoing); _jobs[saved.Id] = job; }
        }
        NotifyListChanged();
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
        SuperDropReceiveHold? hold;
        lock (_gate) _holds.TryGetValue(transferId, out hold);
        if (hold is { Owner: null }) { RemoveHold(hold, SuperDropResumeText.Removed); return; }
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
                lock (_gate) job.Paused = false;
                Records.Delete(job.Outgoing.TransferId);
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
    public void TryAgain(string transferId)
    {
        SendJob? job;
        SuperDropReceiveHold? hold;
        lock (_gate) { _jobs.TryGetValue(transferId, out job); _holds.TryGetValue(transferId, out hold); }
        var now = Options.Clock();
        if (hold is { Owner: null, Incoming.IsFinished: false })
        {
            hold.Contact = now;
            hold.Progress.Contact = now.ToUnixTimeMilliseconds() / 1000.0;
            try { SuperDropHolderRecords.WriteProgress(hold.Holder, hold.Progress); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            hold.Incoming.State = SuperDropIncomingState.Paused;
            hold.Incoming.Sentence = SuperDropResumeText.Paused(hold.Peer.Name);
            hold.Incoming.LastContact = now;
            hold.Incoming.Raise();
            NotifyListChanged();
        }
        if (job is { Paused: true, Outgoing.IsFinished: false })
        {
            job.Contact = now;
            job.Attempt = 0;
            job.NextAttempt = now;
            job.Outgoing.State = SuperDropOutgoingState.Paused;
            job.Outgoing.Sentence = SuperDropResumeText.Paused(job.Outgoing.Peer.Name);
            job.Outgoing.LastContact = now;
            job.Outgoing.Raise();
            NotifyListChanged();
        }
    }

    /// <summary>Remove a paused transfer: the receiver deletes what it holds and the record, the sender forgets it (§13.8).</summary>
    public void Remove(string transferId) => Cancel(transferId);

    private void RemoveHold(SuperDropReceiveHold hold, string sentence)
    {
        try
        {
            var writer = hold.Writer ?? SuperDropTreeWriter.Reopen(hold.Destination, hold.Holder, Ledger);
            writer.Abort();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException)
        {
            try { SuperDropDelete.Tree(hold.Holder); Ledger.Release(hold.Holder); } catch (Exception) { }
        }
        EndHold(hold, false);
        hold.Incoming.Outcome = SuperDropWireOutcome.CancelledByUser;
        hold.Incoming.State = SuperDropIncomingState.Cancelled;
        hold.Incoming.Sentence = sentence;
        hold.Incoming.IsFinished = true;
        hold.Incoming.Raise();
        NotifyListChanged();
    }

    /// <summary>Connect by a typed address (§19.4): the computer found, or the sentence.</summary>
    public Task<SuperDropConnectResult> ConnectAsync(string typed, SuperDropId? expecting = null, CancellationToken cancel = default) =>
        SuperDropConnector.RunAsync(this, typed, expecting, cancel);

    // ---- what the sessions tell the engine ----------------------------------------------------------------------------------

    internal void Log(string line) { lock (_gate) { _log.Add(DateTimeOffset.UtcNow.ToString("HH:mm:ss.fff") + " " + line); if (_log.Count > 500) _log.RemoveAt(0); } }
    internal void NotifyListChanged() { try { ListChanged?.Invoke(); } catch (Exception e) { Log("a ListChanged handler threw: " + e.GetType().Name); } }
    internal void NotePeerSeen(SuperDropPeerRef peer) { try { PeerSeen?.Invoke(peer); } catch (Exception e) { Log("a PeerSeen handler threw: " + e.GetType().Name); } }
    internal void RaiseQuestion(SuperDropIncoming incoming) { NotifyListChanged(); try { QuestionAsked?.Invoke(incoming); } catch (Exception e) { Log("a QuestionAsked handler threw: " + e.GetType().Name); } }
    internal void RaisePairingAsked(SuperDropPairingInfo info) { try { PairingAsked?.Invoke(info); } catch (Exception e) { Log("a PairingAsked handler threw: " + e.GetType().Name); } }
    internal IDisposable HoldAwake() => KeepAwake.Hold();

    internal void AddIncoming(SuperDropIncoming incoming, SuperDropReceiveSession? session)
    {
        lock (_gate)
        {
            // the id on the wire is the sender's word: two lines may use the same one, and a card must never be answered for another's question
            var wire = incoming.TransferId;
            for (var n = 2; _receivers.ContainsKey(incoming.TransferId); n++) incoming.TransferId = wire + "-" + n;
            _incoming.Add(incoming);
            if (session is not null) _receivers[incoming.TransferId] = session;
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
