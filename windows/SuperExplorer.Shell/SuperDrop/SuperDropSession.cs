using System.Threading.Channels;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// What a session on one line shares, sender or receiver: one loop that runs the work posted to it (frames, timers, the person's answers) one at a time, the reader task, the pings,
/// and the pairing of §14 that may ride on the line. The conversation itself is a Core machine; this class only carries it out.
/// </summary>
internal abstract class SuperDropSession
{
    private readonly Channel<Func<ValueTask>> _events = Channel.CreateUnbounded<Func<ValueTask>>(new UnboundedChannelOptions { SingleReader = true });
    private readonly SemaphoreSlim _credits = new(16, 16);
    private readonly TaskCompletionSource _over = new(TaskCreationOptions.RunContinuationsAsynchronously);

    protected SuperDropSession(SuperDropEngine engine, SuperDropTlsLine line)
    {
        Engine = engine;
        Line = line;
    }

    protected SuperDropEngine Engine { get; }
    protected SuperDropTlsLine Line { get; }
    protected SuperDropEngineOptions Options => Engine.Options;
    protected CancellationTokenSource Stop { get; } = new();
    /// <summary>The transfer's machine has ended (the line may still stay for a pairing).</summary>
    protected bool Ended { get; set; }
    /// <summary>The session is over: the loop leaves.</summary>
    protected bool Over { get; set; }
    protected bool LineBroken { get; set; }
    protected DateTimeOffset Born { get; } = DateTimeOffset.UtcNow;
    public Task Finished => _over.Task;

    // ---- the loop ------------------------------------------------------------------------------------------------------

    /// <summary>For a simulated crash: the line is cut and the loop ends at once.</summary>
    internal void AbortLine() { LineBroken = true; Over = true; Line.Abort(); Stop.Cancel(); _events.Writer.TryComplete(); }

    public void Post(Func<ValueTask> work) => _events.Writer.TryWrite(work);

    protected async Task LoopAsync()
    {
        try
        {
            await foreach (var work in _events.Reader.ReadAllAsync().ConfigureAwait(false))
            {
                try { await work().ConfigureAwait(false); }
                catch (Exception e) when (e is not OperationCanceledException) { await OnUnexpectedAsync(e).ConfigureAwait(false); }
                if (Over) break;
            }
        }
        finally
        {
            Stop.Cancel();
            _over.TrySetResult();
        }
    }

    protected abstract ValueTask OnUnexpectedAsync(Exception e);
    protected abstract ValueTask OnWireAsync(int lane, WireItem item);
    protected abstract ValueTask OnTickAsync();

    protected void StartReader(SuperDropTlsLine line, int lane)
    {
        _ = Task.Run(async () =>
        {
            try
            {
                while (!Stop.IsCancellationRequested)
                {
                    await _credits.WaitAsync(Stop.Token).ConfigureAwait(false);
                    var item = await SuperDropWire.ReadAsync(line, Stop.Token).ConfigureAwait(false);
                    Post(async () => { try { await OnWireAsync(lane, item).ConfigureAwait(false); } finally { _credits.Release(); } });
                    if (item.Kind is WireKind.Closed or WireKind.Broken or WireKind.Malformed) return;
                }
            }
            catch (OperationCanceledException) { }
        });
    }

    protected void StartTicker()
    {
        _ = Task.Run(async () =>
        {
            try
            {
                while (!Stop.IsCancellationRequested)
                {
                    await Task.Delay(Engine.Tick, Stop.Token).ConfigureAwait(false);
                    Post(OnTickAsync);
                }
            }
            catch (OperationCanceledException) { }
        });
    }

    /// <summary>§13.2: a ping every few seconds from the hello on, whatever else is on the line. It has a task of its own, so a long piece of local work never silences the line.</summary>
    protected void StartPings(SuperDropTlsLine line)
    {
        _ = Task.Run(async () =>
        {
            try
            {
                var ping = new SuperDropMessage.Ping();
                while (!Stop.IsCancellationRequested && !line.IsClosed)
                {
                    await Task.Delay(Options.Timings.Ping, Stop.Token).ConfigureAwait(false);
                    await SuperDropWire.SendAsync(line, ping, Stop.Token).ConfigureAwait(false);
                }
            }
            catch (Exception e) when (e is OperationCanceledException || SuperDropWire.IsLineError(e)) { }
        });
    }

    protected async ValueTask<bool> TrySendAsync(SuperDropMessage message)
    {
        if (LineBroken || Line.IsClosed) return false;
        try { await SuperDropWire.SendAsync(Line, message, Stop.Token).ConfigureAwait(false); return true; }
        catch (Exception e) when (e is OperationCanceledException || SuperDropWire.IsLineError(e)) { LineBroken = true; return false; }
    }

    protected SuperDropPeerRef PeerRef(string? helloName, string? helloOs)
    {
        var name = helloName is { Length: > 0 } n ? SuperDropWireText.HelloName(n) : "";
        if (name.Length == 0) name = Engine.Options.KnownPeer?.Invoke(Line.PeerId)?.Name ?? SuperDropName.Fallback(Line.PeerId);
        var os = helloOs is "mac" or "windows" ? helloOs : "computer";
        return new SuperDropPeerRef(Line.PeerId, name, os);
    }

    // ---- pairing (§14) --------------------------------------------------------------------------------------------------

    protected SuperDropPairingMachine? Pair { get; private set; }
    protected SuperDropPairingInfo? PairInfo { get; private set; }
    private DateTimeOffset _pairStarted;
    private bool _pairOver;
    protected bool PairActive => Pair is not null && !_pairOver && Pair.Phase != SuperDropPairingPhase.Finished;

    public SuperDropPairingInfo? CurrentPairing => PairInfo;

    /// <summary>The peer as the pairing and the trust book name it. Set by the subclass once the hello is read.</summary>
    protected abstract SuperDropPeerRef CurrentPeer { get; }
    protected abstract bool PeerSpeaksPairing { get; }
    /// <summary>What a pairing ended as, and the transfer it rode with, if any.</summary>
    protected abstract ValueTask OnPairingEndedAsync(SuperDropPairingResult result);

    protected async ValueTask StartPairingAsync(bool alone, bool incoming)
    {
        if (Pair is not null || Line.IsClosed || !Options.Capabilities.Pair || !PeerSpeaksPairing) return;
        var role = incoming ? SuperDropPairingRole.Responder : SuperDropPairingRole.Initiator;
        Pair = new SuperDropPairingMachine(role, Options.Identity.Id, Line.PeerId, SuperDropPairCode.RandomNonce(Options.Random));
        var book = Options.Trust.Book();
        PairInfo = new SuperDropPairingInfo { Id = PairId, Peer = CurrentPeer, Incoming = incoming, Alone = alone, LookalikeOf = book.IsTrusted(Line.PeerId) ? null : book.Lookalike(Line.PeerId, CurrentPeer.Name)?.Name };
        _pairStarted = DateTimeOffset.UtcNow;
        Engine.RegisterPairing(PairInfo, this);
        AttachPairing(PairInfo);
        if (!incoming) await RunPairAsync(Pair.Handle(new SuperDropPairingEvent.Start(alone))).ConfigureAwait(false);
        PairInfo.Raise();
        if (alone || incoming) Engine.RaisePairingAsked(PairInfo);
    }

    protected abstract string PairId { get; }
    /// <summary>The transfer the pairing rides with shows it.</summary>
    protected virtual void AttachPairing(SuperDropPairingInfo info) { }

    /// <summary>A pairing message. True when it was one (and has been dealt with).</summary>
    protected async ValueTask<bool> HandlePairMessageAsync(SuperDropMessage message)
    {
        switch (message)
        {
            case SuperDropMessage.PairWant:
                if (!Options.Capabilities.Pair || !PeerSpeaksPairing) return false; // the caller ends the line: a computer that did not say pair:1 may not use it
                if (Pair is null && !Ended && InitiatesWhenAsked) await StartPairingAsync(alone: false, incoming: false).ConfigureAwait(false);
                return true;
            case SuperDropMessage.Pair or SuperDropMessage.PairNonce or SuperDropMessage.PairOpen or SuperDropMessage.PairMatch:
                if (!Options.Capabilities.Pair || !PeerSpeaksPairing) return false;
                if (message is SuperDropMessage.Pair pair && Pair is null)
                {
                    await StartPairingAsync(pair.Alone, incoming: true).ConfigureAwait(false);
                }
                if (Pair is null) { await RunPairAsync([new SuperDropPairingAction.Finish(SuperDropPairingResult.Failed)]).ConfigureAwait(false); return true; }
                await RunPairAsync(Pair.Handle(new SuperDropPairingEvent.Received(message))).ConfigureAwait(false);
                return true;
            default: return false;
        }
    }

    /// <summary>A side that opens the line is the initiator of §14.4 and starts when the other says <c>pairwant</c>.</summary>
    protected virtual bool InitiatesWhenAsked => false;

    private async ValueTask RunPairAsync(IReadOnlyList<SuperDropPairingAction> actions)
    {
        foreach (var action in actions)
        {
            switch (action)
            {
                case SuperDropPairingAction.Send send:
                    await TrySendAsync(send.Message).ConfigureAwait(false);
                    break;
                case SuperDropPairingAction.ShowCode code:
                    PairInfo!.Code = code.Code;
                    PairInfo.Raise();
                    Engine.NotifyListChanged();
                    // it was trusted before: the other side only needs this computer's yes (§14.4)
                    if (Options.Trust.Book().IsTrusted(Line.PeerId)) await PressAsync(true).ConfigureAwait(false);
                    break;
                case SuperDropPairingAction.Finish finish:
                    await PairFinishedAsync(finish.Result).ConfigureAwait(false);
                    break;
            }
        }
    }

    private async ValueTask PairFinishedAsync(SuperDropPairingResult result)
    {
        if (_pairOver) return;
        _pairOver = true;
        // the trust is on disk before anybody is told (§14.5)
        if (result.Kind == SuperDropPairingResultKind.Trusted) Engine.StoreTrust(CurrentPeer, Line.PeerPublicKey);
        if (PairInfo is { } info)
        {
            var who = info.Peer.Name;
            info.Sentence = result.Kind switch
            {
                SuperDropPairingResultKind.Trusted => SuperDropTrustText.TrustedLine(who),
                SuperDropPairingResultKind.Rejected => SuperDropTrustText.Mismatch(who),
                SuperDropPairingResultKind.TimedOut => SuperDropTrustText.PairingTimedOut(who),
                _ => SuperDropTrustText.PairingFailed(who),
            };
            info.Result = result;
            info.MyPress ??= Pair?.MyPress;
            info.PeerPress = Pair?.PeerPress;
            info.Raise();
        }
        if (result.Kind == SuperDropPairingResultKind.Failed) await TrySendAsync(new SuperDropMessage.Error("protocol")).ConfigureAwait(false);
        Engine.UnregisterPairing(PairInfo);
        Engine.NotifyListChanged();
        await OnPairingEndedAsync(result).ConfigureAwait(false);
    }

    public void PostPress(bool ok) => Post(() => PressAsync(ok));

    /// <summary>The person closes the card, or the computer was blocked: whatever the pairing has reached, nothing is trusted (§14.6).</summary>
    public void PostCancelPairing() => Post(async () =>
    {
        if (PairActive) await RunPairAsync([new SuperDropPairingAction.Finish(SuperDropPairingResult.LineEnded)]).ConfigureAwait(false);
    });

    protected async ValueTask PressAsync(bool ok)
    {
        if (Pair is null || Pair.Phase != SuperDropPairingPhase.Comparing || Pair.MyPress is not null) return;
        if (PairInfo is { } info) { info.MyPress = ok; info.Raise(); }
        await RunPairAsync(Pair.Handle(new SuperDropPairingEvent.Press(ok))).ConfigureAwait(false);
    }

    /// <summary>Two minutes after the first pairing message with no result: nothing is trusted (§14.6).</summary>
    protected async ValueTask PairTickAsync()
    {
        if (PairActive && DateTimeOffset.UtcNow - _pairStarted >= Options.Timings.Pairing)
            await RunPairAsync(Pair!.Handle(new SuperDropPairingEvent.Timeout())).ConfigureAwait(false);
    }

    /// <summary>The line ended before the pairing had a result (§14.6).</summary>
    protected async ValueTask PairLineEndedAsync()
    {
        if (PairActive) await RunPairAsync([new SuperDropPairingAction.Finish(SuperDropPairingResult.LineEnded)]).ConfigureAwait(false);
    }
}
