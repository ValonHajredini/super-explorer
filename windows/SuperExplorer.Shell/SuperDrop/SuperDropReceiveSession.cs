using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// The receiving end of one line (§9.3, §10): a question, then the files into a hidden working folder, then the items landed. The conversation is
/// <see cref="SuperDropReceiveMachine"/>; this class gives it a disk, a person and a clock. One line, one loop, one thing at a time.
/// </summary>
internal sealed class SuperDropReceiveSession : SuperDropSession
{
    private SuperDropReceiveMachine _machine = null!;
    private string _destination = "";
    private SuperDropVolumeFacts _facts = new(null, null, null, null);
    private SuperDropIncoming? _incoming;
    private SuperDropTreeWriter? _writer;
    private readonly Dictionary<int, SuperDropFileSink> _sinks = [];
    private SuperDropMessage.Hello? _peerHello;
    private SuperDropPeerRef? _peer;
    private string? _rawOffer;
    private readonly List<string> _rawParts = [];
    private DateTimeOffset _askedAt;
    private bool _firstHandled, _pairingOnly, _questionHeld, _lingering;
    private IDisposable? _awake;
    private long _lastRaiseTicks;
    private SuperDropReceiveHold? _hold;
    private readonly Dictionary<int, int> _sinkIndex = [];
    private long _lastRecordTicks = Environment.TickCount64, _bytesSinceRecord;
    private bool _recordDirty;
    private bool LogDisk(Exception e) { Engine.Log("disk: " + e.GetType().Name + " " + e.Message); return true; }
    private SuperDropFileFinisher? _finisher;
    /// <summary>Files whose last byte has arrived and whose answer (checked, or a disk failure) the machine has not been told yet, in the order they ended; the list index is what the record may call finished once the answer is good.</summary>
    private readonly Queue<(int Lane, int Index, Task<SuperDropFinishResult> Result)> _finishing = new();

    public SuperDropReceiveSession(SuperDropEngine engine, SuperDropTlsLine line) : base(engine, line) { }

    public SuperDropIncoming? Incoming => _incoming;
    protected override SuperDropPeerRef CurrentPeer => _peer ??= PeerRef(_peerHello?.Name, _peerHello?.Os);
    protected override bool PeerSpeaksPairing => _peerHello?.CanPair == true;
    protected override void AttachPairing(SuperDropPairingInfo info) { if (_incoming is not null) { _incoming.Pairing = info; _incoming.Raise(); } }
    protected override string PairId => "pair-" + Guid.NewGuid().ToString("N")[..16];

    /// <summary>Runs the line to its end. Never throws.</summary>
    public async Task RunAsync()
    {
        try
        {
            _destination = Options.ReceiveFolder();
            _facts = await Task.Run(() => (Options.Volume ?? SuperDropVolume.Read)(_destination)).ConfigureAwait(false);
            _machine = new SuperDropReceiveMachine(Options.Name(), Options.Os, _facts.FreeBytes, _facts.MaxFileSize, Options.ReceiveRules, _destination.Length,
                Engine.HelloCaps, Options.Random);
            StartReader(Line, 0);
            StartTicker();
            Post(() => RunAsync(_machine.Handle(SuperDropReceiveEvent.Start), 0));
            await LoopAsync().ConfigureAwait(false);
        }
        catch (Exception e) when (e is not OutOfMemoryException) { Engine.Log("receive session: " + e.GetType().Name + " " + e.Message); }
        finally
        {
            Cleanup();
            if (LineBroken || _machine?.Outcome is null) Line.Abort(); else await Line.CloseAsync().ConfigureAwait(false);
            Line.Dispose();
            Engine.SessionOver(this);
        }
    }

    // ---- what arrives ----------------------------------------------------------------------------------------------------

    protected override async ValueTask OnWireAsync(int lane, WireItem item)
    {
        if (Over) return;
        if (_lingering) { await LingerAsync(item).ConfigureAwait(false); return; }
        switch (item.Kind)
        {
            case WireKind.Closed or WireKind.Broken:
                LineBroken = item.Kind == WireKind.Broken || LineBroken;
                await PairLineEndedAsync().ConfigureAwait(false);
                if (_pairingOnly) { await FinishAsync(SuperDropWireOutcome.PairingOnly).ConfigureAwait(false); return; }
                await RunAsync(_machine.Handle(SuperDropReceiveEvent.ConnectionClosed, lane), lane).ConfigureAwait(false);
                if (!Ended) await FinishAsync(SuperDropWireOutcome.Fail(SuperDropFailureKind.ConnectionLost)).ConfigureAwait(false);
                return;
            case WireKind.Malformed:
                await EndViolationAsync().ConfigureAwait(false);
                return;
            case WireKind.Data:
                await OnDataAsync(lane, item).ConfigureAwait(false);
                return;
        }
        var message = item.Message!;
        if (message is SuperDropMessage.Ping) return;
        if (message is SuperDropMessage.Hello hello) { await OnHelloAsync(hello, lane).ConfigureAwait(false); return; }
        if (_pairingOnly) { if (!await HandlePairMessageAsync(message).ConfigureAwait(false)) await EndViolationAsync().ConfigureAwait(false); return; }
        if (_machine.Phase == SuperDropReceivePhase.AwaitOffer && !_firstHandled)
        {
            _firstHandled = true;
            switch (message)
            {
                case SuperDropMessage.Pair { Alone: true } when Options.Capabilities.Pair && PeerSpeaksPairing:
                    await StartPairingOnlyAsync(message).ConfigureAwait(false);
                    return;
                case SuperDropMessage.Offer offer:
                    await OnOfferAsync(offer, item.Json!, lane).ConfigureAwait(false);
                    return;
                case SuperDropMessage.Resume or SuperDropMessage.Join:
                    await OnContinuationAsync(message, lane).ConfigureAwait(false);
                    return;
            }
        }
        if (message is SuperDropMessage.ListPart && _machine.Phase == SuperDropReceivePhase.Asking && item.Json is not null) _rawParts.Add(item.Json);
        if (await HandlePairMessageAsync(message).ConfigureAwait(false)) return;
        await RunAsync(_machine.Handle(SuperDropReceiveEvent.Received(message), lane), lane).ConfigureAwait(false);
        if (message is SuperDropMessage.Change change && _hold is { } held) NoteChange(held, change);
        if (message is SuperDropMessage.ListPart { Last: true } && _incoming is not null) { _incoming.NamesChanged = _machine.NamesReport; _incoming.Raise(); Engine.NotifyListChanged(); }
    }

    private async ValueTask OnHelloAsync(SuperDropMessage.Hello hello, int lane)
    {
        if (_peerHello is not null) { await EndViolationAsync().ConfigureAwait(false); return; }
        _peerHello = hello;
        _peer = PeerRef(hello.Name, hello.Os);
        await RunAsync(_machine.Handle(SuperDropReceiveEvent.Received(hello), lane), lane).ConfigureAwait(false);
        if (Ended) return;
        Engine.NotePeerSeen(_peer);
        if (_machine.ResumeAgreed) StartPings(Line);
        // §14.4: this side does not trust the sender yet — it may start
        if (Options.Capabilities.Pair && hello.CanPair)
        {
            var book = Options.Trust.Book();
            if (!book.IsTrusted(Line.PeerId) && !book.IsBlocked(Line.PeerId)) await TrySendAsync(new SuperDropMessage.PairWant()).ConfigureAwait(false);
        }
    }

    private async ValueTask StartPairingOnlyAsync(SuperDropMessage first)
    {
        // a pairing with no file counts as a question (§14.8) and a refused one gets `busy` and a closed line (§14.7)
        var admission = Options.Admitter.Admit(Line.PeerId);
        if (admission.Kind != SuperDropAdmissionKind.Show)
        {
            await TrySendAsync(new SuperDropMessage.Error("busy", null, null, admission.Kind == SuperDropAdmissionKind.Limited ? admission.WaitSeconds : null)).ConfigureAwait(false);
            await FinishAsync(admission.Kind == SuperDropAdmissionKind.Limited ? SuperDropWireOutcome.Limited(admission.WaitSeconds) : SuperDropWireOutcome.Busy).ConfigureAwait(false);
            return;
        }
        _pairingOnly = true;
        Engine.Log("pairing only from " + Line.PeerId.Short);
        await HandlePairMessageAsync(first).ConfigureAwait(false);
    }

    protected override async ValueTask OnPairingEndedAsync(SuperDropPairingResult result)
    {
        if (_pairingOnly || _lingering)
        {
            if (_pairingOnly) Ended = true;
            Over = true;
            return;
        }
        if (result.Kind == SuperDropPairingResultKind.Failed && !Ended) await RunAsync(_machine.Handle(SuperDropReceiveEvent.Malformed), 0).ConfigureAwait(false);
        await ValueTask.CompletedTask;
    }

    private async ValueTask EndViolationAsync()
    {
        if (_pairingOnly) { await TrySendAsync(new SuperDropMessage.Error("protocol")).ConfigureAwait(false); Ended = true; Over = true; return; }
        await RunAsync(_machine.Handle(SuperDropReceiveEvent.Malformed), 0).ConfigureAwait(false);
        if (!Ended) await FinishAsync(SuperDropWireOutcome.FailedProtocol).ConfigureAwait(false);
    }

    /// <summary>After the transfer ended the line stays for a pairing that is still being compared (§14.6): only pairing messages count.</summary>
    private async ValueTask LingerAsync(WireItem item)
    {
        if (item.Kind != WireKind.Message) { LineBroken = true; await PairLineEndedAsync().ConfigureAwait(false); Over = true; return; }
        if (item.Message is SuperDropMessage.Ping) return;
        if (!await HandlePairMessageAsync(item.Message!).ConfigureAwait(false)) { await PairLineEndedAsync().ConfigureAwait(false); Over = true; }
    }

    private async ValueTask OnOfferAsync(SuperDropMessage.Offer offer, string json, int lane)
    {
        _rawOffer = json;
        var id = Line.PeerId;
        // one question at a time per sender, until it is accepted (§9.3 rule 8): the refusal is not counted against the sender
        if (!Engine.TryBeginQuestion(id)) { await DeclineEarlyAsync(offer, SuperDropWireOutcome.Busy, null).ConfigureAwait(false); return; }
        _questionHeld = true;
        var admission = Options.Admitter.Admit(id); // blocked, hidden, over the limit: no card, no sound, nothing (§14.7)
        if (admission.Kind != SuperDropAdmissionKind.Show)
        {
            var wait = admission.Kind == SuperDropAdmissionKind.Limited ? admission.WaitSeconds : (int?)null;
            await DeclineEarlyAsync(offer, wait is { } w ? SuperDropWireOutcome.Limited(w) : SuperDropWireOutcome.Busy, wait).ConfigureAwait(false);
            return;
        }
        await RunAsync(_machine.Handle(SuperDropReceiveEvent.Received(offer), lane), lane).ConfigureAwait(false);
    }

    private async ValueTask DeclineEarlyAsync(SuperDropMessage.Offer offer, SuperDropWireOutcome outcome, int? wait)
    {
        await TrySendAsync(new SuperDropMessage.Decline(offer.Id, SuperDropDeclineReason.Busy, null, wait)).ConfigureAwait(false);
        await FinishAsync(outcome).ConfigureAwait(false);
    }

    /// <summary>A <c>resume</c> as the first message after the hello (§13.4); a <c>join</c> (§15.3) is not built and is answered as a transfer nobody holds.</summary>
    private async ValueTask OnContinuationAsync(SuperDropMessage message, int lane)
    {
        if (message is not SuperDropMessage.Resume resume || !_machine.ResumeAgreed) { await RefuseContinuationAsync("unknown").ConfigureAwait(false); return; }
        var (kind, held) = Engine.Book.Answer(resume.Id, Line.PeerId);
        switch (kind)
        {
            case SuperDropResumeAnswerKind.Saved:
                await TrySendAsync(new SuperDropMessage.Saved(resume.Id)).ConfigureAwait(false);
                await FinishAsync(SuperDropWireOutcome.NotOurs).ConfigureAwait(false);
                return;
            case SuperDropResumeAnswerKind.Later: await RefuseContinuationAsync("later").ConfigureAwait(false); return;
            case SuperDropResumeAnswerKind.Proceed when held is not null: break;
            default: await RefuseContinuationAsync("unknown").ConfigureAwait(false); return;
        }
        // several new lines for one transfer: the newest valid resume wins and the older line is closed (§13.7 rule 3)
        if (held.Owner is { } older && older != this)
        {
            older.PostBreak();
            try { await held.PausedSignal.Task.WaitAsync(TimeSpan.FromSeconds(10)).ConfigureAwait(false); }
            catch (TimeoutException) { await RefuseContinuationAsync("later").ConfigureAwait(false); return; }
        }
        if (held.Owner is not null) { await RefuseContinuationAsync("later").ConfigureAwait(false); return; }
        var restored = await TryRestoreAsync(held).ConfigureAwait(false);
        if (!restored) await RefuseContinuationAsync("unknown").ConfigureAwait(false);
    }

    private async ValueTask RefuseContinuationAsync(string code)
    {
        await TrySendAsync(new SuperDropMessage.Error(code)).ConfigureAwait(false);
        await FinishAsync(SuperDropWireOutcome.NotOurs).ConfigureAwait(false);
    }

    private async ValueTask<bool> TryRestoreAsync(SuperDropReceiveHold held)
    {
        SuperDropReconciled recon;
        try
        {
            recon = await Task.Run(() =>
            {
                _writer = held.Writer ?? SuperDropTreeWriter.Reopen(held.Destination, held.Holder, Engine.Ledger);
                var holder = held.Holder;
                return SuperDropResumeRules.Reconcile(held.List, held.Progress, planned => SizeOnDisk(holder, planned));
            }).ConfigureAwait(false);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException && LogDisk(e)) { return false; }
        held.Writer = _writer;
        held.Done.Clear();
        for (var i = 0; i < recon.Next && i < held.List.Count; i++)
            if (held.List.Planned(i).Entry.Kind == SuperDropEntryKind.File && !held.Progress.Skipped.Contains(i)) held.Done.Add(i);
        held.Owner = this;
        held.ResetPausedSignal();
        _hold = held;
        _incoming = held.Incoming;
        _peer = held.Peer;
        _destination = held.Destination;
        _incoming.Peer = _peer;
        EndQuestionHold();
        held.Contact = Options.Clock();
        _lastRecordTicks = Environment.TickCount64;
        _incoming.State = SuperDropIncomingState.Receiving;
        _incoming.Sentence = null;
        _incoming.LastContact = held.Contact;
        _incoming.CanResume = true;
        _incoming.Bytes = recon.Bytes;
        _incoming.FilesDone = recon.FilesDone;
        _incoming.DataStarted = Options.Clock();
        _incoming.LastActivity = _incoming.DataStarted;
        _incoming.Raise();
        _finisher ??= new SuperDropFileFinisher(Math.Clamp(Environment.ProcessorCount, 2, 8));
        _awake = Engine.HoldAwake();
        Engine.NotifyListChanged();
        var actions = _machine.Restore(held.Offer, held.List, recon.Next, recon.At, recon.FilesDone, recon.Bytes, held.Progress.Skipped.ToHashSet(), recon.Expected, _peerHello);
        held.Progress.Next = recon.Next;
        held.Progress.At = recon.At;
        await RunAsync(actions, 0).ConfigureAwait(false);
        return true;
    }

    internal static long? SizeOnDisk(string holder, SuperDropPlannedEntry planned)
    {
        try
        {
            var info = new FileInfo(PathUtil.Extended(HolderPath(holder, planned)));
            return info.Exists ? info.Length : null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    private static string HolderPath(string holder, SuperDropPlannedEntry planned)
    {
        var path = holder;
        foreach (var part in planned.WrittenPath.Split('/')) path = PathUtil.Combine(path, part);
        return path;
    }

    private void DeletePartial(SuperDropPlannedEntry planned)
    {
        try
        {
            var path = PathUtil.Extended(HolderPath(_writer!.Holder, planned));
            if (File.Exists(path) && !File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint)) File.Delete(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    // ---- the record (§13.5) ------------------------------------------------------------------------------------------------

    private void MakeHold(SuperDropMessage.Offer offer, SuperDropList list)
    {
        var peer = CurrentPeer;
        var now = Options.Clock();
        var saved = new SuperDropSavedList
        {
            Id = offer.Id, Peer = peer.Id.Text, PeerName = peer.Name, PeerOs = peer.Os, Destination = _destination,
            Offer = _rawOffer ?? "", Parts = [.. _rawParts], Created = now.ToUnixTimeMilliseconds() / 1000.0,
        };
        var progress = new SuperDropProgress { Id = offer.Id, Next = FirstFile(list, new HashSet<int>(), []), At = 0, Contact = now.ToUnixTimeMilliseconds() / 1000.0 };
        try
        {
            SuperDropHolderRecords.WriteList(_writer!.Holder, saved);
            SuperDropHolderRecords.WriteProgress(_writer.Holder, progress);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Engine.Log("record: " + e.Message); return; }
        _hold = new SuperDropReceiveHold
        {
            Incoming = _incoming!, Peer = peer, Offer = offer, List = list, Destination = _destination, Holder = _writer.Holder, Writer = _writer,
            Saved = saved, Progress = progress, Contact = now, Owner = this,
        };
        _incoming!.CanResume = true;
        Engine.AddHold(_hold);
    }

    private static int FirstFile(SuperDropList list, ISet<int> done, ICollection<int> skipped)
    {
        for (var i = 0; i < list.Count; i++)
            if (list.Planned(i).Entry.Kind == SuperDropEntryKind.File && !done.Contains(i) && !skipped.Contains(i)) return i;
        return list.Count;
    }

    /// <summary>The line is gone: wait for every worker to end the files it had (§13.5), and count the good ones, in order, as finished. The machine is not told: it has ended.</summary>
    private async ValueTask CollectFinishedAsync()
    {
        var stillGood = true;
        while (_finishing.TryDequeue(out var head))
        {
            SuperDropFinishResult result;
            try { result = await head.Result.ConfigureAwait(false); } catch (Exception) { result = SuperDropFinishResult.DiskFailed; }
            if (result == SuperDropFinishResult.Good && stillGood && _hold is { } hold && head.Index >= 0) hold.Done.Add(head.Index);
            else stillGood = false;
        }
    }

    private void FlushSinks()
    {
        foreach (var sink in _sinks.Values) { try { sink.Flush(); } catch (Exception e) when (e is IOException or ObjectDisposedException) { } }
    }

    private void WriteRecordIfDue(int minimumMilliseconds)
    {
        if (Environment.TickCount64 - _lastRecordTicks >= minimumMilliseconds) StartRecordFlush(); // never on the loop: see StartRecordFlush
    }

    /// <summary>Replaces <c>.resume.json</c> with where the disk stands (after the partial file was flushed).</summary>
    private void WriteRecord()
    {
        if (_hold is not { } hold || Engine.Crashed) return;
        // what the record says is on the disk before it says it: the half-written file is flushed, every file finished since the last record is made durable (one parallel step)
        FlushSinks();
        try { _writer?.MakeFinishedDurable(); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Engine.Log("durable: " + e.Message); return; }
        var next = FirstFile(hold.List, hold.Done, hold.Progress.Skipped);
        long at = 0;
        foreach (var (lane, sink) in _sinks)
            if (!sink.IsBuffered && _sinkIndex.TryGetValue(lane, out var index) && index == next) at = Math.Min(sink.Written, hold.List.Planned(index).Entry.Size);
        hold.Progress.Next = next;
        hold.Progress.At = at;
        hold.Progress.Contact = Options.Clock().ToUnixTimeMilliseconds() / 1000.0;
        hold.Progress.State = "paused";
        hold.Contact = Options.Clock();
        try { SuperDropHolderRecords.WriteProgress(hold.Holder, hold.Progress); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Engine.Log("record: " + e.Message); }
        _lastRecordTicks = Environment.TickCount64;
        _bytesSinceRecord = 0;
        _recordDirty = false;
    }

    private Task? _recordFlush;

    /// <summary>The background flush holds files of the working folder open: nothing may move or remove that folder (landing, abort) until it has returned.</summary>
    private async ValueTask QuiesceRecordFlushAsync()
    {
        if (_recordFlush is { IsCompleted: false } flush) { try { await flush.ConfigureAwait(false); } catch (Exception) { } }
    }

    /// <summary>
    /// The record that is due while data arrives (every 32 MiB or 5 s), without stopping the line: (1) HERE, on the loop, note how far the partial file has been received and which file is next; (2) another task
    /// makes exactly that durable (<see cref="SuperDropFileSink.FlushWritten"/> and <see cref="SuperDropTreeWriter.MakeFinishedDurable"/>) while receiving goes on; (3) only when that has returned, back on the loop, the record is
    /// written with the NOTED offset, never with how far the file has come by then (§13.5: a record never names more than was flushed). One flush at a time; a record that falls due meanwhile waits for the next one.
    /// </summary>
    private void StartRecordFlush()
    {
        if (_hold is not { } hold || Engine.Crashed || _recordFlush is { IsCompleted: false }) return;
        var next = FirstFile(hold.List, hold.Done, hold.Progress.Skipped);
        long at = 0;
        SuperDropFileSink? partial = null;
        foreach (var (lane, sink) in _sinks)
            if (!sink.IsBuffered && _sinkIndex.TryGetValue(lane, out var index) && index == next) { partial = sink; at = Math.Min(sink.Written, hold.List.Planned(index).Entry.Size); }
        _lastRecordTicks = Environment.TickCount64; // the next one is due a full period after this one was asked for
        _bytesSinceRecord = 0;
        var writer = _writer;
        _recordFlush = Task.Run(() => { partial?.FlushWritten(at); writer?.MakeFinishedDurable(); }) // 2: durable, off the loop
            .ContinueWith(flushed =>
            {
                if (flushed.IsCompletedSuccessfully) Post(() => { WriteRecordAt(next, at); return ValueTask.CompletedTask; }); // 3: back on the loop, the record names what was flushed
                else Engine.Log("durable: " + flushed.Exception?.GetBaseException().Message);
            }, TaskScheduler.Default);
    }

    private void WriteRecordAt(int next, long at)
    {
        if (_hold is not { } hold || Engine.Crashed || Ended || Over) return;
        hold.Progress.Next = next;
        hold.Progress.At = at;
        hold.Progress.Contact = Options.Clock().ToUnixTimeMilliseconds() / 1000.0;
        hold.Progress.State = "paused";
        hold.Contact = Options.Clock();
        try { SuperDropHolderRecords.WriteProgress(hold.Holder, hold.Progress); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Engine.Log("record: " + e.Message); }
        _recordDirty = false;
    }

    private void NoteChange(SuperDropReceiveHold hold, SuperDropMessage.Change change)
    {
        var skipped = _machine.Skipped;
        foreach (var index in skipped) if (!hold.Progress.Skipped.Contains(index)) hold.Progress.Skipped.Add(index);
        foreach (var c in change.Files)
            if (!skipped.Contains(c.Index)) { hold.Progress.Sizes.RemoveAll(p => p[0] == c.Index); hold.Progress.Sizes.Add([c.Index, c.Size]); }
        _recordDirty = true;
        WriteRecord();
    }

    /// <summary>The line is to be dropped now: another line took the transfer over, or the app is quitting (§13.3, §13.7).</summary>
    public void PostBreak() => Post(async () =>
    {
        if (Over || Ended) return;
        LineBroken = true;
        await RunAsync(_machine.Handle(SuperDropReceiveEvent.ConnectionClosed), 0).ConfigureAwait(false);
        if (!Ended) await FinishAsync(SuperDropWireOutcome.Fail(SuperDropFailureKind.ConnectionLost)).ConfigureAwait(false);
    });

    private async ValueTask OnDataAsync(int lane, WireItem item)
    {
        var actions = _machine.Handle(SuperDropReceiveEvent.DataReceived(item.Offset, item.Bytes.Length), lane);
        if (actions.Count > 0) { await RunAsync(actions, lane).ConfigureAwait(false); return; }
        if (!_sinks.TryGetValue(lane, out var sink)) { await EndViolationAsync().ConfigureAwait(false); return; }
        try { await sink.WriteAsync(item.Bytes, Stop.Token).ConfigureAwait(false); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException && LogDisk(e))
        {
            await RunAsync(_machine.Handle(SuperDropReceiveEvent.DiskFailed, lane), lane).ConfigureAwait(false);
            return;
        }
        if (_incoming is { } incoming)
        {
            incoming.Bytes = _machine.BytesReceived;
            incoming.LastActivity = Options.Clock();
            MaybeRaise(incoming);
        }
        // §13.5: what the record says is on the disk: at the latest every 5 s while data arrives and every 32 MiB
        if (_hold is not null)
        {
            _recordDirty = true;
            _bytesSinceRecord += item.Bytes.Length;
            if (_bytesSinceRecord >= SuperDropResume.RecordBytes || Environment.TickCount64 - _lastRecordTicks >= SuperDropResume.RecordSeconds * 1000) StartRecordFlush();
        }
    }

    private void MaybeRaise(SuperDropIncoming incoming)
    {
        var now = Environment.TickCount64;
        if (now - _lastRaiseTicks < 100) return;
        _lastRaiseTicks = now;
        incoming.Raise();
    }

    // ---- the person, and time -------------------------------------------------------------------------------------------

    /// <summary>The first answer counted: tell the machine.</summary>
    public void PostAnswer(bool accept) => Post(async () =>
    {
        if (Ended) return;
        if (accept) EndQuestionHold(); // an accepted question is closed: the same sender may ask again, side by side (§9.3 rule 8)
        await RunAsync(_machine.Handle(accept ? SuperDropReceiveEvent.UserAccepted : SuperDropReceiveEvent.UserDeclined), 0).ConfigureAwait(false);
    });

    public void PostCancel() => Post(async () =>
    {
        if (Over) return;
        if (_pairingOnly) { Ended = true; Over = true; await TrySendAsync(new SuperDropMessage.Cancel("")).ConfigureAwait(false); return; }
        if (Ended) { await PairLineEndedAsync().ConfigureAwait(false); Over = true; return; }
        _incoming?.Question.Withdraw();
        await RunAsync(_machine.Handle(SuperDropReceiveEvent.UserCancelled), 0).ConfigureAwait(false);
    });

    protected override async ValueTask OnTickAsync()
    {
        if (Over) return;
        await PairTickAsync().ConfigureAwait(false);
        if (Over || Ended || _pairingOnly) return;
        var now = DateTimeOffset.UtcNow;
        if (!_firstHandled && now - Born > Options.Timings.Hello)
        {
            await RunAsync(_machine.Handle(SuperDropReceiveEvent.HelloTimeout), 0).ConfigureAwait(false);
            return;
        }
        if (_machine.Phase == SuperDropReceivePhase.Asking && _incoming is not null && now - _askedAt > Options.Timings.Answer)
        {
            _incoming.Question.Expire();
            await RunAsync(_machine.Handle(SuperDropReceiveEvent.AnswerTimeout), 0).ConfigureAwait(false);
            return;
        }
        if (_hold is not null && _recordDirty) WriteRecordIfDue(1000);
        var limit = _machine.ResumeAgreed ? Options.Timings.Dead : Options.Timings.Idle;
        if (_machine.Phase != SuperDropReceivePhase.AwaitHello && Line.SilentFor > limit)
            await RunAsync(_machine.Handle(SuperDropReceiveEvent.IdleTimeout), 0).ConfigureAwait(false);
    }

    protected override async ValueTask OnUnexpectedAsync(Exception e)
    {
        Engine.Log("receive: " + e.GetType().Name + " " + e.Message);
        if (Ended) { Over = true; return; }
        if (SuperDropWire.IsLineError(e)) { LineBroken = true; await RunAsync(_machine.Handle(SuperDropReceiveEvent.ConnectionClosed), 0).ConfigureAwait(false); }
        else await RunAsync(_machine.Handle(SuperDropReceiveEvent.DiskFailed), 0).ConfigureAwait(false);
        if (!Ended) await FinishAsync(SuperDropWireOutcome.Fail(SuperDropFailureKind.Disk)).ConfigureAwait(false);
    }

    // ---- what the machine asks for ---------------------------------------------------------------------------------------

    private async ValueTask RunAsync(IReadOnlyList<SuperDropAction> actions, int lane)
    {
        foreach (var action in actions)
        {
            switch (action)
            {
                case SuperDropAction.Send send:
                    await TrySendAsync(send.Message).ConfigureAwait(false);
                    break;
                case SuperDropAction.Ask ask:
                    await AskAsync(ask).ConfigureAwait(false);
                    break;
                case SuperDropAction.BeginWriting begin:
                    await BeginWritingAsync(begin.Offer).ConfigureAwait(false);
                    break;
                case SuperDropAction.OpenFile open:
                    await OpenFileAsync(open, lane).ConfigureAwait(false);
                    break;
                case SuperDropAction.CheckFile check:
                    await CheckFileAsync(check, lane).ConfigureAwait(false);
                    break;
                case SuperDropAction.Verify:
                    await VerifyAsync().ConfigureAwait(false);
                    break;
                case SuperDropAction.Finish finish:
                    await FinishAsync(finish.Outcome).ConfigureAwait(false);
                    return;
            }
            if (Ended && action is not SuperDropAction.Send) { }
        }
    }

    private async ValueTask AskAsync(SuperDropAction.Ask ask)
    {
        var peer = CurrentPeer;
        var book = Options.Trust.Book();
        var trusted = book.IsTrusted(peer.Id);
        _incoming = new SuperDropIncoming
        {
            TransferId = ask.Offer.Id,
            Peer = peer,
            Question = new SuperDropQuestionState(ask.HasRoom),
            Started = Options.Clock(),
        };
        _incoming.PeerTrusted = trusted;
        _incoming.LookalikeOf = trusted ? null : book.Lookalike(peer.Id, peer.Name)?.Name;
        _incoming.Offer = ask.Offer;
        _incoming.TotalBytes = ask.Offer.Size;
        _incoming.Files = ask.Offer.Count;
        _incoming.Links = ask.Offer.Links;
        _incoming.HasRoom = ask.HasRoom;
        _incoming.Pairing = PairInfo;
        _incoming.TooLargeLimit = ask.Limit;
        _incoming.DestinationFolder = _destination;
        _incoming.CanResume = _machine.ResumeAgreed;
        _askedAt = DateTimeOffset.UtcNow;
        Engine.AddIncoming(_incoming, this);
        // NB16: a one-time ticket the person already said yes with (to the passed-on question); spent here, so nobody is asked twice
        var ticketed = ask.HasRoom && ask.Offer.Ticket.Length > 0 && Options.TicketSpender?.Invoke(peer.Id, ask.Offer) == true;
        if (!ticketed) Engine.RaiseQuestion(_incoming);
        if (ask.HasRoom && (ticketed || SuperDropAutoAccept.Applies(peer.Id, book)) && _incoming.Question.Answer(SuperDropAnswer.Accept, SuperDropAnswerRoute.Automatic))
        {
            _incoming.AcceptedWithoutAsking = true;
            EndQuestionHold();
            await RunAsync(_machine.Handle(SuperDropReceiveEvent.UserAccepted), 0).ConfigureAwait(false);
        }
        await ValueTask.CompletedTask;
    }

    private void EndQuestionHold()
    {
        if (!_questionHeld) return;
        _questionHeld = false;
        Engine.EndQuestion(Line.PeerId);
    }

    private async ValueTask BeginWritingAsync(SuperDropMessage.Offer offer)
    {
        var list = _machine.List!;
        try
        {
            await Task.Run(() =>
            {
                _writer = SuperDropTreeWriter.Begin(_destination, Engine.Ledger, offer.Id[..8]);
                foreach (var planned in list.Entries)
                {
                    if (planned.Entry.Kind == SuperDropEntryKind.Folder) _writer.CreateFolder(planned);
                    else if (planned.Entry.Kind == SuperDropEntryKind.Link) _writer.WriteLink(planned);
                }
            }).ConfigureAwait(false);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException && LogDisk(e))
        {
            await RunAsync(_machine.Handle(SuperDropReceiveEvent.DiskFailed), 0).ConfigureAwait(false);
            return;
        }
        if (_machine.ResumeAgreed) MakeHold(offer, list);
        if (_incoming is { } incoming)
        {
            incoming.State = SuperDropIncomingState.Receiving;
            incoming.DataStarted = Options.Clock();
            incoming.LastActivity = incoming.DataStarted;
            incoming.Lines = 1;
            incoming.Raise();
        }
        _finisher = new SuperDropFileFinisher(Math.Clamp(Environment.ProcessorCount, 2, 8));
        _awake = Engine.HoldAwake();
        Engine.NotifyListChanged();
    }

    private async ValueTask OpenFileAsync(SuperDropAction.OpenFile open, int lane)
    {
        if (_sinks.Remove(lane, out var old)) old.Dispose();
        try
        {
            var planned = _machine.List!.Planned(open.Index);
            // a file that starts again from byte 0 (§13.6) must not meet what it left behind
            if (open.At == 0 && _hold is not null) DeletePartial(planned);
            _sinks[lane] = _writer!.OpenFile(planned, open.At, buffered: open.At == 0);
            _sinks[lane].Log = Engine.Log;
            _sinkIndex[lane] = open.Index;
            if (_incoming is { } incoming) { incoming.CurrentFile = planned.WrittenPath; }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException && LogDisk(e))
        {
            await RunAsync(_machine.Handle(SuperDropReceiveEvent.DiskFailed, lane), lane).ConfigureAwait(false);
        }
    }

    private async ValueTask CheckFileAsync(SuperDropAction.CheckFile check, int lane)
    {
        if (!_sinks.Remove(lane, out var sink)) { await RunAsync(_machine.Handle(SuperDropReceiveEvent.DiskFailed, lane), lane).ConfigureAwait(false); return; }
        Task<SuperDropFinishResult> result;
        if (sink.IsBuffered && _finisher is { } finisher)
            result = await finisher.SubmitAsync(sink, check.Sha256, Stop.Token).ConfigureAwait(false); // a worker hashes, writes and finishes it; the answer comes back in order
        else
        {
            SuperDropFinishResult now;
            try { using (sink) now = string.Equals(sink.Complete().Sha256, check.Sha256, StringComparison.OrdinalIgnoreCase) ? SuperDropFinishResult.Good : SuperDropFinishResult.BadHash; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException && LogDisk(e)) { now = SuperDropFinishResult.DiskFailed; }
            result = Task.FromResult(now);
        }
        var finishedIndex = _sinkIndex.Remove(lane, out var idx) ? idx : -1;
        _finishing.Enqueue((lane, finishedIndex, result));
        if (!result.IsCompleted) _ = result.ContinueWith(_ => Post(DrainFinishedAsync), TaskScheduler.Default);
        await DrainFinishedAsync().ConfigureAwait(false);
    }

    /// <summary>Tells the machine the answers that are in, strictly in the order the files ended (the machine keeps one queue per line).</summary>
    private async ValueTask DrainFinishedAsync()
    {
        while (_finishing.TryPeek(out var head) && head.Result.IsCompleted)
        {
            _finishing.Dequeue();
            if (Ended || Over) continue;
            var (lane, index, task) = head;
            var outcome = task.IsFaulted ? SuperDropFinishResult.DiskFailed : task.Result;
            if (outcome == SuperDropFinishResult.Skipped) continue;
            if (outcome == SuperDropFinishResult.DiskFailed) { await RunAsync(_machine.Handle(SuperDropReceiveEvent.DiskFailed, lane), lane).ConfigureAwait(false); continue; }
            if (_incoming is { } incoming) { incoming.FilesDone = _machine.FilesDone + 1; incoming.Bytes = _machine.BytesReceived; }
            if (outcome == SuperDropFinishResult.Good && _hold is { } held && index >= 0) { held.Done.Add(index); _recordDirty = true; WriteRecordIfDue(1000); }
            await RunAsync(_machine.Handle(SuperDropReceiveEvent.FileChecked(outcome == SuperDropFinishResult.Good), lane), lane).ConfigureAwait(false);
            if (_incoming is { } done) { done.FilesDone = _machine.FilesDone; MaybeRaise(done); }
        }
    }
    private async ValueTask VerifyAsync()
    {
        var list = _machine.List!;
        bool ok;
        await QuiesceRecordFlushAsync().ConfigureAwait(false);
        try
        {
            var landed = await Task.Run(() => { _writer!.MakeFinishedDurable(); _writer.FinishFolders(); return _writer.Land(list.Entries); }).ConfigureAwait(false);
            ok = true;
            if (_incoming is { } incoming)
                incoming.SavedPaths = list.Entries.Where(p => !p.WrittenPath.Contains('/')).Select(p => landed[p.WrittenPath]).ToList();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException && LogDisk(e)) { ok = false; }
        await RunAsync(_machine.Handle(SuperDropReceiveEvent.Verified(ok)), 0).ConfigureAwait(false);
    }

    // ---- the end ----------------------------------------------------------------------------------------------------------

    private async ValueTask FinishAsync(SuperDropWireOutcome outcome)
    {
        if (Ended) return;
        if (Engine.Crashed) { Ended = true; Over = true; return; }
        Ended = true;
        if (outcome.Kind == SuperDropWireOutcomeKind.Failed && outcome.Failure == SuperDropFailureKind.Version) Engine.RaiseIncompatible(_peer, _peerHello);
        EndQuestionHold();
        if (outcome.Kind == SuperDropWireOutcomeKind.Paused && _hold is not null)
        {
            // §13.5: the record is the last thing written, after the workers have ended every file they had and each of them is safe on disk
            await CollectFinishedAsync().ConfigureAwait(false);
            WriteRecord();
        }
        foreach (var sink in _sinks.Values) sink.Dispose();
        _sinks.Clear();
        await QuiesceRecordFlushAsync().ConfigureAwait(false);
        if (_finisher is { } workers) { _finisher = null; await Task.Run(workers.Stop).ConfigureAwait(false); } // no worker may still write into the folder that is about to go
        if (outcome.Kind != SuperDropWireOutcomeKind.Paused || _hold is null)
        {
            // what was written is taken away BEFORE anybody is told it is over: a person who sees "Cancelled" finds nothing left
            if (outcome.Kind != SuperDropWireOutcomeKind.Done && _writer is { } writer) await Task.Run(writer.Abort).ConfigureAwait(false);
            if (_hold is { } over) Engine.EndHold(over, outcome.Kind == SuperDropWireOutcomeKind.Done);
        }
        else
        {
            _hold.Owner = null;
            _hold.PausedSignal.TrySetResult();
            if (_peer is not null) _hold.Peer = _peer;
        }
        var peer = _peer;
        if (_incoming is { } incoming)
        {
            incoming.Outcome = outcome;
            if (outcome.Kind == SuperDropWireOutcomeKind.Paused) { incoming.LastContact = Options.Clock(); incoming.Attempts = 0; }
            incoming.State = outcome.Kind switch
            {
                SuperDropWireOutcomeKind.Done => SuperDropIncomingState.Saved,
                SuperDropWireOutcomeKind.Declined => SuperDropIncomingState.Declined,
                SuperDropWireOutcomeKind.NoAnswer => SuperDropIncomingState.TimedOut,
                SuperDropWireOutcomeKind.CancelledByUser or SuperDropWireOutcomeKind.CancelledByPeer or SuperDropWireOutcomeKind.SenderGaveUp => SuperDropIncomingState.Cancelled,
                SuperDropWireOutcomeKind.Paused => SuperDropIncomingState.Paused,
                _ => SuperDropIncomingState.Failed,
            };
            incoming.Sentence = outcome.Kind == SuperDropWireOutcomeKind.Paused ? SuperDropResumeText.Paused(peer?.Name ?? "")
                : SuperDropWireOutcomeText.ForReceiver(outcome, peer?.Name ?? "", incoming.CurrentFile ?? "");
            if (outcome.Kind == SuperDropWireOutcomeKind.Done && _writer is { MacDataDropped: true } w) incoming.MacDataNote = w.MacDataSentence;
            incoming.IsFinished = outcome.Kind != SuperDropWireOutcomeKind.Paused;
            incoming.Question.Withdraw();
            incoming.Raise();
        }
        _awake?.Dispose();
        _awake = null;
        Engine.NotifyListChanged();
        // the pairing may outlive the transfer: the person is comparing codes (§14.6); a question nobody answered is the exception
        var lingers = PairActive && !LineBroken && outcome.Kind is not (SuperDropWireOutcomeKind.NoAnswer or SuperDropWireOutcomeKind.SenderGaveUp or SuperDropWireOutcomeKind.Busy or SuperDropWireOutcomeKind.Limited)
            && !(outcome.Kind == SuperDropWireOutcomeKind.Failed);
        if (lingers) { _lingering = true; return; }
        await PairLineEndedAsync().ConfigureAwait(false);
        Over = true;
    }

    private void Cleanup()
    {
        if (Engine.Crashed) { foreach (var sink in _sinks.Values) { try { sink.Dispose(); } catch (Exception) { } } _sinks.Clear(); _finisher?.Stop(); return; }
        foreach (var sink in _sinks.Values) sink.Dispose();
        _sinks.Clear();
        _finisher?.Stop();
        _finisher = null;
        try { _recordFlush?.Wait(); } catch (Exception) { }
        if (!Ended && _machine?.Outcome is null) _writer?.Abort();
        EndQuestionHold();
        _awake?.Dispose();
        if (_incoming is { IsFinished: false, State: not SuperDropIncomingState.Paused } open)
        {
            open.IsFinished = true;
            open.State = SuperDropIncomingState.Failed;
            open.Raise();
        }
        Engine.NotifyListChanged();
    }
}

/// <summary>What the receiver keeps of a transfer that was accepted and then lost its line (§13): the card, the agreed list, the working folder and the record. One owner (a line) at a time.</summary>
internal sealed class SuperDropReceiveHold
{
    public required SuperDropIncoming Incoming { get; init; }
    public required SuperDropPeerRef Peer { get; set; }
    public required SuperDropMessage.Offer Offer { get; init; }
    public required SuperDropList List { get; init; }
    public required string Destination { get; init; }
    public required string Holder { get; init; }
    public SuperDropTreeWriter? Writer { get; set; }
    public required SuperDropSavedList Saved { get; init; }
    public required SuperDropProgress Progress { get; init; }
    public DateTimeOffset Contact { get; set; }
    public SuperDropReceiveSession? Owner { get; set; }
    public HashSet<int> Done { get; } = [];
    public TaskCompletionSource PausedSignal { get; private set; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    public void ResetPausedSignal() => PausedSignal = new(TaskCreationOptions.RunContinuationsAsynchronously);
}

/// <summary>The words of §13.9.</summary>
internal static class SuperDropResumeText
{
    public static string Paused(string name) => $"Paused — waiting for {name}";
    public static string NoContact(string name) => $"No contact with {name} for 24 hours";
    public static string Forgot(string name) => $"{name} no longer has this transfer";
    public const string Removed = "Removed";
}
