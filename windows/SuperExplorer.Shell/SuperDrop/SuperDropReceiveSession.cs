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
    private SuperDropFileFinisher? _finisher;
    /// <summary>Files whose last byte has arrived and whose answer (checked, or a disk failure) the machine has not been told yet, in the order they ended.</summary>
    private readonly Queue<(int Lane, Task<SuperDropFinishResult> Result)> _finishing = new();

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

    /// <summary>A <c>resume</c> or a <c>join</c> as the first message after the hello (§13.4, §15.3). Not built yet: answered as a transfer nobody holds.</summary>
    private async ValueTask OnContinuationAsync(SuperDropMessage message, int lane)
    {
        await TrySendAsync(new SuperDropMessage.Error("unknown")).ConfigureAwait(false);
        await FinishAsync(SuperDropWireOutcome.NotOurs).ConfigureAwait(false);
    }

    private async ValueTask OnDataAsync(int lane, WireItem item)
    {
        var actions = _machine.Handle(SuperDropReceiveEvent.DataReceived(item.Offset, item.Bytes.Length), lane);
        if (actions.Count > 0) { await RunAsync(actions, lane).ConfigureAwait(false); return; }
        if (!_sinks.TryGetValue(lane, out var sink)) { await EndViolationAsync().ConfigureAwait(false); return; }
        try { await sink.WriteAsync(item.Bytes, Stop.Token).ConfigureAwait(false); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException)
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
        Engine.RaiseQuestion(_incoming);
        if (ask.HasRoom && SuperDropAutoAccept.Applies(peer.Id, book) && _incoming.Question.Answer(SuperDropAnswer.Accept, SuperDropAnswerRoute.Automatic))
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
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException)
        {
            await RunAsync(_machine.Handle(SuperDropReceiveEvent.DiskFailed), 0).ConfigureAwait(false);
            return;
        }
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
            _sinks[lane] = _writer!.OpenFile(planned, open.At, buffered: open.At == 0);
            if (_incoming is { } incoming) { incoming.CurrentFile = planned.WrittenPath; }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException)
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
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException) { now = SuperDropFinishResult.DiskFailed; }
            result = Task.FromResult(now);
        }
        _finishing.Enqueue((lane, result));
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
            var (lane, task) = head;
            var outcome = task.IsFaulted ? SuperDropFinishResult.DiskFailed : task.Result;
            if (outcome == SuperDropFinishResult.Skipped) continue;
            if (outcome == SuperDropFinishResult.DiskFailed) { await RunAsync(_machine.Handle(SuperDropReceiveEvent.DiskFailed, lane), lane).ConfigureAwait(false); continue; }
            if (_incoming is { } incoming) { incoming.FilesDone = _machine.FilesDone + 1; incoming.Bytes = _machine.BytesReceived; }
            await RunAsync(_machine.Handle(SuperDropReceiveEvent.FileChecked(outcome == SuperDropFinishResult.Good), lane), lane).ConfigureAwait(false);
            if (_incoming is { } done) { done.FilesDone = _machine.FilesDone; MaybeRaise(done); }
        }
    }
    private async ValueTask VerifyAsync()
    {
        var list = _machine.List!;
        bool ok;
        try
        {
            var landed = await Task.Run(() => { _writer!.FinishFolders(); return _writer.Land(list.Entries); }).ConfigureAwait(false);
            ok = true;
            if (_incoming is { } incoming)
                incoming.SavedPaths = list.Entries.Where(p => !p.WrittenPath.Contains('/')).Select(p => landed[p.WrittenPath]).ToList();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException) { ok = false; }
        await RunAsync(_machine.Handle(SuperDropReceiveEvent.Verified(ok)), 0).ConfigureAwait(false);
    }

    // ---- the end ----------------------------------------------------------------------------------------------------------

    private async ValueTask FinishAsync(SuperDropWireOutcome outcome)
    {
        if (Ended) return;
        Ended = true;
        if (outcome.Kind == SuperDropWireOutcomeKind.Failed && outcome.Failure == SuperDropFailureKind.Version) Engine.RaiseIncompatible(_peer, _peerHello);
        EndQuestionHold();
        foreach (var sink in _sinks.Values) sink.Dispose();
        _sinks.Clear();
        if (_finisher is { } workers) { _finisher = null; await Task.Run(workers.Stop).ConfigureAwait(false); } // no worker may still write into the folder that is about to go
        if (outcome.Kind != SuperDropWireOutcomeKind.Paused)
        {
            // what was written is taken away BEFORE anybody is told it is over: a person who sees "Cancelled" finds nothing left
            if (outcome.Kind != SuperDropWireOutcomeKind.Done && _writer is { } writer) await Task.Run(writer.Abort).ConfigureAwait(false);
        }
        else _writer?.Dispose();
        var peer = _peer;
        if (_incoming is { } incoming)
        {
            incoming.Outcome = outcome;
            incoming.State = outcome.Kind switch
            {
                SuperDropWireOutcomeKind.Done => SuperDropIncomingState.Saved,
                SuperDropWireOutcomeKind.Declined => SuperDropIncomingState.Declined,
                SuperDropWireOutcomeKind.NoAnswer => SuperDropIncomingState.TimedOut,
                SuperDropWireOutcomeKind.CancelledByUser or SuperDropWireOutcomeKind.CancelledByPeer or SuperDropWireOutcomeKind.SenderGaveUp => SuperDropIncomingState.Cancelled,
                SuperDropWireOutcomeKind.Paused => SuperDropIncomingState.Paused,
                _ => SuperDropIncomingState.Failed,
            };
            incoming.Sentence = SuperDropWireOutcomeText.ForReceiver(outcome, peer?.Name ?? "", incoming.CurrentFile ?? "");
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
        foreach (var sink in _sinks.Values) sink.Dispose();
        _sinks.Clear();
        _finisher?.Stop();
        _finisher = null;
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

/// <summary>What the receiver keeps of a transfer that was accepted and then lost its line (§13): not built yet.</summary>
internal sealed class SuperDropReceiveHold { }
