using System.Net;
using System.Threading.Channels;
using System.Security.Cryptography;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>What the sender made of the person's selection before it asked: the offer, the list in parts and the files on disk.</summary>
internal sealed record SuperDropPrepared
{
    public required SuperDropManifest Manifest { get; init; }
    public required SuperDropMessage.Offer Offer { get; init; }
    public required IReadOnlyList<SuperDropMessage.ListPart> Parts { get; init; }
    public required SuperDropSendShape Shape { get; init; }

    public static SuperDropPrepared Make(SuperDropManifest manifest, ISuperDropRandom random)
    {
        var id = SuperDropWireText.NewTransferId(random);
        var items = manifest.Tops.Take(SuperDropMessage.Offer.MaxItems).Select(t => new SuperDropOfferItem(t.WireName, t.IsFolder)).ToList();
        var kind = "";
        if (manifest.Tops.Count == 1 && !manifest.Tops[0].IsFolder)
        {
            var ext = Path.GetExtension(manifest.Tops[0].WireName).TrimStart('.').ToLowerInvariant();
            if (ext.Length is > 0 and <= 40 && ext.All(char.IsAsciiLetterOrDigit)) kind = ext;
        }
        var offer = new SuperDropMessage.Offer(id, manifest.FileCount, manifest.FolderCount, manifest.Size, manifest.Tops.Count, items)
        {
            Links = manifest.Links,
            Largest = manifest.Largest,
            Kind = kind,
        };
        var wire = manifest.WireEntries;
        return new SuperDropPrepared
        {
            Manifest = manifest,
            Offer = offer,
            Parts = SuperDropMessages.SplitList(id, wire),
            Shape = new SuperDropSendShape(wire.Select(e => e.Kind == SuperDropEntryKind.File).ToList(), wire.Select(e => e.Kind == SuperDropEntryKind.File ? e.Size : 0L).ToList()),
        };
    }
}

/// <summary>
/// The sending end of one line (§9.3): the offer and the list, then — when the person at the other end said yes — the files, in list order, with no
/// round trip between them. The conversation is <see cref="SuperDropSendMachine"/>; this class opens the line, reads the disk and keeps the clocks.
/// </summary>
internal sealed class SuperDropSendSession : SuperDropSession
{
    private readonly SuperDropOutgoing _outgoing;
    private readonly SuperDropPrepared _prepared;
    private readonly SuperDropSendMachine _machine;
    private SuperDropMessage.Hello? _peerHello;
    private SuperDropPeerRef _peer;
    private DateTimeOffset _offerSentAt;
    private long _lastProgressTicks = Environment.TickCount64;
    private long _sentBytes;
    private CancellationTokenSource? _pumpStop;
    private Task? _pump;
    private IDisposable? _awake;
    private bool _lingering;
    private long _lastRaiseTicks;
    private TaskCompletionSource<SuperDropWireOutcome> TransferOver { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

    private readonly SuperDropSavedSend? _saved;
    private readonly bool _resuming;
    private List<SuperDropWalkedEntry> _entries;
    private HashSet<int> _changed = [];
    private HashSet<int> _skip = [];
    private int _startIndex;
    private long _startAt;

    private SuperDropSendSession(SuperDropEngine engine, SuperDropTlsLine line, SuperDropOutgoing outgoing, SuperDropPrepared prepared, SuperDropSavedSend? resumeOf = null) : base(engine, line)
    {
        _outgoing = outgoing;
        _prepared = prepared;
        _peer = outgoing.Peer;
        _saved = resumeOf;
        _resuming = resumeOf is not null;
        _entries = [.. prepared.Manifest.Entries];
        _machine = new SuperDropSendMachine(prepared.Offer, Options.Name(), Options.Os, resumeOf is null ? null : prepared.Shape, resumeOf is not null && !resumeOf.Accepted, engine.HelloCaps);
    }

    protected override SuperDropPeerRef CurrentPeer => _peer;
    protected override bool PeerSpeaksPairing => _peerHello?.CanPair == true;
    protected override bool InitiatesWhenAsked => true;
    protected override void AttachPairing(SuperDropPairingInfo info) { _outgoing.Pairing = info; _outgoing.Raise(); }
    protected override string PairId => "pair-" + _prepared.Offer.Id;

    /// <summary>Opens the line to the computer the person picked (§8.3: the key must give that ID, before anything is sent) and runs the transfer to its end.</summary>
    public static async Task<SuperDropWireOutcome> RunAsync(SuperDropEngine engine, SuperDropOutgoing outgoing, SuperDropPrepared prepared, SuperDropSendHandle handle)
    {
        SuperDropTlsLine? line = null;
        var id = outgoing.Peer.Id;
        var failure = SuperDropWireOutcome.Fail(SuperDropFailureKind.ConnectionLost);
        if (engine.Options.WaitForEndpoint is { } wait && engine.EndpointsFor(id).Count == 0)
        {
            try { await wait(id, handle.Token).ConfigureAwait(false); } catch (OperationCanceledException) when (handle.Cancelled) { return SuperDropWireOutcome.CancelledByUser; }
        }
        foreach (var endpoint in engine.EndpointsFor(id))
        {
            if (handle.Cancelled) return SuperDropWireOutcome.CancelledByUser;
            try
            {
                line = await SuperDropTlsConnector.ConnectAsync(engine.Options.Identity, new IPEndPoint(endpoint.Address, endpoint.Port), id, null, handle.Token).ConfigureAwait(false);
                break;
            }
            catch (SuperDropTlsException e) when (e.Failure == SuperDropTlsFailure.WrongComputer) { failure = SuperDropWireOutcome.Fail(SuperDropFailureKind.WrongComputer); break; }
            catch (OperationCanceledException) when (handle.Cancelled) { return SuperDropWireOutcome.CancelledByUser; }
            catch (Exception e) when (e is IOException or System.Net.Sockets.SocketException or OperationCanceledException or SuperDropTlsException) { }
        }
        if (line is null) return failure;
        var session = new SuperDropSendSession(engine, line, outgoing, prepared);
        handle.Session = session;
        engine.AddSession(session);
        // the transfer is over when the machine says so; a pairing that is still being compared keeps the line (and this session) a while longer
        var run = session.RunLineAsync();
        try
        {
            await Task.WhenAny(session.TransferOver.Task, run).ConfigureAwait(false);
            return session.TransferOver.Task.IsCompleted ? session.TransferOver.Task.Result : await run.ConfigureAwait(false);
        }
        finally { handle.Session = null; }
    }

    /// <summary>One attempt to go on with a paused transfer (§13.4, §13.7): a new line to the same computer, <c>resume</c> instead of <c>offer</c>.</summary>
    public static async Task<SuperDropWireOutcome> RunResumeAsync(SuperDropEngine engine, SuperDropOutgoing outgoing, SuperDropPrepared prepared, SuperDropSavedSend saved, SuperDropSendHandle handle)
    {
        SuperDropTlsLine? line = null;
        var id = outgoing.Peer.Id;
        foreach (var endpoint in engine.EndpointsFor(id))
        {
            if (handle.Cancelled) return SuperDropWireOutcome.CancelledByUser;
            try { line = await SuperDropTlsConnector.ConnectAsync(engine.Options.Identity, new IPEndPoint(endpoint.Address, endpoint.Port), id, null, handle.Token).ConfigureAwait(false); break; }
            catch (OperationCanceledException) when (handle.Cancelled) { return SuperDropWireOutcome.CancelledByUser; }
            catch (Exception e) when (e is IOException or System.Net.Sockets.SocketException or OperationCanceledException or SuperDropTlsException) { }
        }
        if (line is null) return SuperDropWireOutcome.Paused;
        var session = new SuperDropSendSession(engine, line, outgoing, prepared, saved);
        handle.Session = session;
        engine.AddSession(session);
        var run = session.RunLineAsync();
        try
        {
            await Task.WhenAny(session.TransferOver.Task, run).ConfigureAwait(false);
            return session.TransferOver.Task.IsCompleted ? session.TransferOver.Task.Result : await run.ConfigureAwait(false);
        }
        finally { handle.Session = null; }
    }

    private async Task<SuperDropWireOutcome> RunLineAsync()
    {
        try
        {
            StartReader(Line, 0);
            StartTicker();
            Post(() => RunActionsAsync(_machine.Handle(SuperDropSendEvent.Start)));
            await LoopAsync().ConfigureAwait(false);
        }
        catch (Exception e) when (e is not OutOfMemoryException) { Engine.Log("send session: " + e.GetType().Name + " " + e.Message); }
        finally
        {
            _pumpStop?.Cancel();
            if (_pump is not null) { try { await _pump.ConfigureAwait(false); } catch (Exception) { } }
            _awake?.Dispose();
            if (LineBroken) Line.Abort(); else await Line.CloseAsync().ConfigureAwait(false);
            Line.Dispose();
            Engine.SessionOver(this);
        }
        var result = _machine.Outcome ?? SuperDropWireOutcome.Fail(SuperDropFailureKind.ConnectionLost);
        TransferOver.TrySetResult(result);
        return result;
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
                await RunActionsAsync(_machine.Handle(SuperDropSendEvent.ConnectionClosed)).ConfigureAwait(false);
                return;
            case WireKind.Malformed or WireKind.Data:
                await RunActionsAsync(_machine.Handle(SuperDropSendEvent.Malformed)).ConfigureAwait(false); // the other end sends no file
                return;
        }
        var message = item.Message!;
        if (message is SuperDropMessage.Ping) return;
        if (message is SuperDropMessage.Error { Code: "busy" } busy) _machine.BusyWait = busy.Wait is >= 1 and <= 86400 ? busy.Wait : null;
        if (message is SuperDropMessage.Hello hello)
        {
            _peerHello = hello;
            _peer = PeerRef(hello.Name, hello.Os);
            _outgoing.Peer = _peer;
            await RunActionsAsync(_machine.Handle(SuperDropSendEvent.Received(message))).ConfigureAwait(false);
            if (Ended) return;
            _outgoing.CanResume = _machine.ResumeAgreed;
            if (_machine.ResumeAgreed) StartPings(Line);
            // the offer and the list are out; a computer that is not trusted yet starts the pairing right behind them (§14.4)
            Engine.NoteSendContact(_outgoing);
            if (!_resuming && Options.Capabilities.Pair && hello.CanPair && !Options.Trust.Book().IsTrusted(Line.PeerId)) await StartPairingAsync(alone: false, incoming: false).ConfigureAwait(false);
            return;
        }
        if (await HandlePairMessageAsync(message).ConfigureAwait(false)) return;
        var phaseBefore = _machine.Phase;
        await RunActionsAsync(_machine.Handle(SuperDropSendEvent.Received(message))).ConfigureAwait(false);
        if (message is SuperDropMessage.Accept && phaseBefore == SuperDropSendPhase.AwaitAnswer && !Ended) Engine.OnSendAccepted(_outgoing);
        if (message is SuperDropMessage.Have or SuperDropMessage.Go) Engine.NoteSendContact(_outgoing);
    }

    private async ValueTask LingerAsync(WireItem item)
    {
        if (item.Kind != WireKind.Message) { LineBroken = true; await PairLineEndedAsync().ConfigureAwait(false); Over = true; return; }
        if (item.Message is SuperDropMessage.Ping) return;
        if (!await HandlePairMessageAsync(item.Message!).ConfigureAwait(false)) { await PairLineEndedAsync().ConfigureAwait(false); Over = true; }
    }

    protected override async ValueTask OnPairingEndedAsync(SuperDropPairingResult result)
    {
        if (_lingering) { Over = true; return; }
        if (result.Kind == SuperDropPairingResultKind.Failed && !Ended) await RunActionsAsync(_machine.Handle(SuperDropSendEvent.Malformed)).ConfigureAwait(false);
        await ValueTask.CompletedTask;
    }

    // ---- the person and time ----------------------------------------------------------------------------------------------

    public void PostCancel() => Post(async () =>
    {
        if (Over) return;
        if (Ended) { await PairLineEndedAsync().ConfigureAwait(false); Over = true; return; }
        await RunActionsAsync(_machine.Handle(SuperDropSendEvent.UserCancelled)).ConfigureAwait(false);
    });

    protected override async ValueTask OnTickAsync()
    {
        if (Over) return;
        await PairTickAsync().ConfigureAwait(false);
        if (Over || Ended) return;
        var now = DateTimeOffset.UtcNow;
        var phase = _machine.Phase;
        if (phase == SuperDropSendPhase.AwaitHello && now - Born > Options.Timings.Hello)
        { await RunActionsAsync(_machine.Handle(SuperDropSendEvent.HelloTimeout)).ConfigureAwait(false); return; }
        if (phase == SuperDropSendPhase.AwaitAnswer && now - _offerSentAt > Options.Timings.Answer + TimeSpan.FromSeconds(10))
        { await RunActionsAsync(_machine.Handle(SuperDropSendEvent.AnswerTimeout)).ConfigureAwait(false); return; }
        var silent = _machine.ResumeAgreed ? Line.SilentFor : TimeSpan.FromMilliseconds(Environment.TickCount64 - Interlocked.Read(ref _lastProgressTicks));
        var limit = _machine.ResumeAgreed ? Options.Timings.Dead : Options.Timings.Idle;
        if (phase is SuperDropSendPhase.Sending or SuperDropSendPhase.AwaitSaved or SuperDropSendPhase.AwaitHave or SuperDropSendPhase.AwaitGo && silent > limit)
            await RunActionsAsync(_machine.Handle(SuperDropSendEvent.IdleTimeout)).ConfigureAwait(false);
        else if (_machine.ResumeAgreed && phase == SuperDropSendPhase.AwaitAnswer && Line.SilentFor > limit)
            await RunActionsAsync(_machine.Handle(SuperDropSendEvent.IdleTimeout)).ConfigureAwait(false);
    }

    protected override async ValueTask OnUnexpectedAsync(Exception e)
    {
        Engine.Log("send: " + e.GetType().Name + " " + e.Message);
        if (Ended) { Over = true; return; }
        if (SuperDropWire.IsLineError(e)) { LineBroken = true; await RunActionsAsync(_machine.Handle(SuperDropSendEvent.ConnectionClosed)).ConfigureAwait(false); }
        else await RunActionsAsync(_machine.Handle(SuperDropSendEvent.DiskFailed)).ConfigureAwait(false);
        if (!Ended) await FinishAsync(SuperDropWireOutcome.Fail(SuperDropFailureKind.Disk)).ConfigureAwait(false);
    }

    // ---- what the machine asks for ----------------------------------------------------------------------------------------

    private async ValueTask RunActionsAsync(IReadOnlyList<SuperDropAction> actions)
    {
        foreach (var action in actions)
        {
            switch (action)
            {
                case SuperDropAction.Send send:
                    // §13.3: the transfer is written down when the offer is sent: a line that breaks before the answer is seen is a pause
                    if (send.Message is SuperDropMessage.Offer && _machine.ResumeAgreed && !_resuming) _machine.HoldsRecord = Engine.OnOfferSent(_outgoing, _prepared);
                    await TrySendAsync(send.Message).ConfigureAwait(false);
                    if (send.Message is SuperDropMessage.Offer) { _offerSentAt = DateTimeOffset.UtcNow; SetState(SuperDropOutgoingState.Waiting, $"Waiting for {_peer.Name}…"); }
                    break;
                case SuperDropAction.SendList:
                    foreach (var part in _prepared.Parts) await TrySendAsync(part).ConfigureAwait(false);
                    // the last part is queued: an accept from now on has something to answer (§9.3 rule 4)
                    await RunActionsAsync(_machine.Handle(SuperDropSendEvent.ListSent)).ConfigureAwait(false);
                    break;
                case SuperDropAction.CheckChanges check:
                    await CheckChangesAsync(check).ConfigureAwait(false);
                    break;
                case SuperDropAction.BeginSending:
                    BeginSending();
                    break;
                case SuperDropAction.Finish finish:
                    await FinishAsync(finish.Outcome).ConfigureAwait(false);
                    return;
            }
        }
    }

    private void SetState(SuperDropOutgoingState state, string? sentence)
    {
        _outgoing.State = state;
        _outgoing.Sentence = sentence;
        _outgoing.Raise();
        Engine.NotifyListChanged();
    }

    private void BeginSending()
    {
        _awake = Engine.HoldAwake();
        _outgoing.DataStarted = Options.Clock();
        _outgoing.LastActivity = _outgoing.DataStarted;
        _outgoing.TotalBytes = _prepared.Offer.Size;
        _outgoing.Files = _prepared.Offer.Count;
        if (_resuming)
        {
            _skip = _machine.Skipped.Select(k => k.Index).ToHashSet();
            if (_machine.Skipped.Count > 0) _outgoing.SkippedNote = SkippedSentence(_machine.Skipped[0]);
            var sizes = _saved!.Entries.Select(e => e.IsFile ? e.Size : 0L).ToList();
            var sent = SuperDropResume.BytesAfterHave(sizes, _machine.Next, _startAt);
            Interlocked.Exchange(ref _sentBytes, sent);
            _outgoing.Bytes = Math.Max(_outgoing.Bytes, sent);
            _outgoing.FilesDone = Enumerable.Range(0, Math.Min(_machine.Next, _entries.Count)).Count(i => _saved.Entries[i].IsFile);
        }
        SetState(SuperDropOutgoingState.Sending, null);
        _pumpStop = CancellationTokenSource.CreateLinkedTokenSource(Stop.Token);
        var token = _pumpStop.Token;
        _pump = Task.Run(async () =>
        {
            try
            {
                await PumpAsync(token).ConfigureAwait(false);
                Post(() => RunActionsAsync(_machine.Handle(SuperDropSendEvent.AllSent)));
            }
            catch (OperationCanceledException) { }
            catch (Exception e) when (SuperDropWire.IsLineError(e)) { LineBroken = true; Post(() => RunActionsAsync(_machine.Handle(SuperDropSendEvent.ConnectionClosed))); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropSendDiskException)
            {
                Engine.Log("send disk: " + e.Message);
                Post(() => RunActionsAsync(_machine.Handle(SuperDropSendEvent.DiskFailed)));
            }
        });
    }

    // ---- a resume: what changed while the line was down (§13.6) ------------------------------------------------------------

    private static SuperDropStamp Stamp(SuperDropFileStamp s) => new(s.Size, s.WriteTime * 100, s.Volume, BitConverter.ToUInt64(s.FileId.ToByteArray(), 0));

    private async ValueTask CheckChangesAsync(SuperDropAction.CheckChanges check)
    {
        var saved = _saved!;
        var changes = new List<SuperDropSizeChange>();
        var changed = new HashSet<int>();
        try
        {
            await Task.Run(() =>
            {
                if (saved.Entries.Count != _entries.Count) throw new SuperDropSendDiskException("What was listed is not what is there any more.");
                for (var i = 0; i < _entries.Count; i++)
                {
                    var listed = saved.Entries[i];
                    if (listed.Path != _entries[i].Entry.Path || listed.IsFile != (_entries[i].Entry.Kind == SuperDropEntryKind.File)) throw new SuperDropSendDiskException("What was listed is not what is there any more.");
                    if (i < check.Next || !listed.IsFile) continue;
                    var now = SuperDropFileStamp.Read(_entries[i].DiskPath) ?? throw new SuperDropSendDiskException("A file cannot be read any more.");
                    if (saved.StampOf(i) is { } before && !SuperDropChangeRule.Changed(Stamp(before), Stamp(now))) continue;
                    if (saved.StampOf(i) is null && now.Size == listed.Size) continue;
                    changed.Add(i);
                    _entries[i] = _entries[i] with { Entry = _entries[i].Entry with { Size = now.Size }, Stamp = now };
                    if (now.Size != listed.Size) changes.Add(new SuperDropSizeChange(i, now.Size));
                }
            }).ConfigureAwait(false);
        }
        catch (SuperDropSendDiskException e)
        {
            Engine.Log("send resume: " + e.Message);
            await RunActionsAsync(_machine.Handle(SuperDropSendEvent.DiskFailed)).ConfigureAwait(false);
            return;
        }
        _changed = changed;
        _startIndex = check.Next;
        _startAt = changed.Contains(check.Next) ? 0 : check.At;
        await RunActionsAsync(_machine.Handle(SuperDropSendEvent.ChangesChecked(changes))).ConfigureAwait(false);
    }

    private string SkippedSentence(SuperDropSkip skip) => skip.Reason == SuperDropDeclineReason.Size
        ? SuperDropWireOutcomeText.ForSender(SuperDropWireOutcome.TooLarge(skip.Max), _peer.Name)
        : $"Not enough space on {_peer.Name} for {(_entries.Count > skip.Index ? _entries[skip.Index].Entry.Path : "a file")}";

    /// <summary>Quit, or a wish to go on elsewhere: the line is dropped now and the transfer is paused (§13.3).</summary>
    public void PostBreak() => Post(async () =>
    {
        if (Over || Ended) return;
        _pumpStop?.Cancel();
        LineBroken = true;
        await RunActionsAsync(_machine.Handle(SuperDropSendEvent.ConnectionClosed)).ConfigureAwait(false);
        if (!Ended) await FinishAsync(SuperDropWireOutcome.Fail(SuperDropFailureKind.ConnectionLost)).ConfigureAwait(false);
    });

    // ---- the files ---------------------------------------------------------------------------------------------------------

    /// <summary>A small file read, and hashed, ahead of its turn (by a worker, while the line is busy with the files before it).</summary>
    private sealed record SmallRead(byte[] Data, int Length, string Sha256);

    private const int LookAheadFiles = 64;
    private const long LookAheadBytes = 16 * 1024 * 1024;

    private async Task PumpAsync(CancellationToken cancel)
    {
        var id = _prepared.Offer.Id;
        var entries = _entries;
        var batch = new SuperDropBatch(Line);
        // Small files are read and hashed by workers up to 64 files / 16 MiB ahead of the one being sent; the frames still go out one file after the other in list order, byte for byte as before.
        var ahead = new Dictionary<int, Task<SmallRead>>();
        using var workers = new SemaphoreSlim(Math.Clamp(Environment.ProcessorCount - 1, 2, 6));
        var scan = _startIndex;
        long aheadBytes = 0;
        try
        {
            for (var index = _startIndex; index < entries.Count; index++)
            {
                cancel.ThrowIfCancellationRequested();
                for (; scan < entries.Count && scan < index + LookAheadFiles && aheadBytes < LookAheadBytes; scan++)
                {
                    if (scan < index || !IsSmall(entries[scan]) || _skip.Contains(scan) || (scan == _startIndex && _startAt > 0)) continue;
                    var at = entries[scan];
                    aheadBytes += at.Entry.Size;
                    ahead[scan] = Task.Run(() => ReadSmallAsync(at, workers, cancel), cancel);
                }
                var walked = entries[index];
                if (walked.Entry.Kind != SuperDropEntryKind.File || _skip.Contains(index)) continue;
                Task<SmallRead>? read = null;
                if (ahead.Remove(index, out var started)) { read = started; aheadBytes -= walked.Entry.Size; }
                await SendFileAsync(id, index, walked, batch, read, cancel, index == _startIndex ? _startAt : 0).ConfigureAwait(false);
            }
            await batch.FlushAsync(cancel).ConfigureAwait(false);
        }
        finally
        {
            foreach (var task in ahead.Values) { try { await task.ConfigureAwait(false); } catch (Exception) { } } // none is left running
        }
    }

    private static bool IsSmall(SuperDropWalkedEntry walked) =>
        walked.Entry.Kind == SuperDropEntryKind.File && walked.Entry.Size <= SuperDropBatch.SmallFile && walked.BigValues is null or { Count: 0 };

    private static async Task<SmallRead> ReadSmallAsync(SuperDropWalkedEntry walked, SemaphoreSlim workers, CancellationToken cancel)
    {
        await workers.WaitAsync(cancel).ConfigureAwait(false);
        try
        {
            var own = (int)walked.Entry.Size;
            var data = System.Buffers.ArrayPool<byte>.Shared.Rent(Math.Max(own, 1));
            try
            {
                using (var stream = SuperDropFileStamp.OpenForSending(walked.DiskPath))
                {
                    var got = 0;
                    while (got < own)
                    {
                        var read = stream.Read(data, got, own - got);
                        if (read == 0) throw new SuperDropSendDiskException("The file is shorter than it was listed.");
                        got += read;
                    }
                    if (stream.Read(data, 0, 1) != 0) throw new SuperDropSendDiskException("The file is longer than it was listed.");
                }
                return new SmallRead(data, own, Convert.ToHexStringLower(SHA256.HashData(data.AsSpan(0, own))));
            }
            catch { System.Buffers.ArrayPool<byte>.Shared.Return(data); throw; }
        }
        finally { workers.Release(); }
    }

    private async ValueTask SendFileAsync(string id, int index, SuperDropWalkedEntry walked, SuperDropBatch batch, Task<SmallRead>? prefetched, CancellationToken cancel, long startAt = 0)
    {
        var own = walked.Entry.Size;
        var big = walked.BigValues;
        var fileMessage = SuperDropMessages.Frame(new SuperDropMessage.File(id, index, startAt));
        _outgoing.CurrentFile = walked.Entry.Path;
        if (IsSmall(walked) && startAt == 0)
        {
            // §15.7: a small file goes out in one write, with its neighbours (the frames are the same bytes as if sent one by one)
            var small = prefetched is not null ? await prefetched.ConfigureAwait(false) : await Task.Run(() => ReadSmallAsync(walked, _readers, cancel), cancel).ConfigureAwait(false);
            try
            {
                batch.Add(fileMessage);
                if (own > 0) batch.Add(SuperDropFrame.Data(0, small.Data.AsSpan(0, small.Length).ToArray()).Encode());
                batch.Add(SuperDropMessages.Frame(new SuperDropMessage.FileEnd(id, index, small.Sha256)));
            }
            finally { System.Buffers.ArrayPool<byte>.Shared.Return(small.Data); }
            await batch.MaybeFlushAsync(cancel).ConfigureAwait(false);
            Progress(own);
            _outgoing.FilesDone++;
            return;
        }
        await batch.FlushAsync(cancel).ConfigureAwait(false);
        await Line.WriteFramesAsync(fileMessage, cancel).ConfigureAwait(false);
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        long offset = 0;
        await using (var stream = SuperDropFileStamp.OpenForSending(walked.DiskPath))
        {
            // §13.5 rule 3: a hash cannot be saved; the part the receiver has is read again here, and the pings go on meanwhile (they have a task of their own)
            if (startAt > 0)
            {
                var prefixBuffer = System.Buffers.ArrayPool<byte>.Shared.Rent(SuperDropTlsLine.MaxSendDataBytes);
                try
                {
                    while (offset < startAt)
                    {
                        var want = (int)Math.Min(prefixBuffer.Length, startAt - offset);
                        var read = await stream.ReadAsync(prefixBuffer.AsMemory(0, want), cancel).ConfigureAwait(false);
                        if (read == 0) throw new SuperDropSendDiskException("The file is shorter than it was listed.");
                        hash.AppendData(prefixBuffer, 0, read);
                        offset += read;
                    }
                }
                finally { System.Buffers.ArrayPool<byte>.Shared.Return(prefixBuffer); }
            }
            // Two stages side by side: this task reads and hashes (SHA-256 is the slow part, and cannot be split), a second one encrypts and writes the frames. At most four 1 MiB pieces are in flight.
            var pieces = Channel.CreateBounded<(byte[] Buffer, int Length, long Offset)>(new BoundedChannelOptions(4) { SingleReader = true, SingleWriter = true });
            using var stopReading = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            var reader = Task.Run(async () =>
            {
                try
                {
                    long at = startAt;
                    while (at < own)
                    {
                        stopReading.Token.ThrowIfCancellationRequested();
                        var buffer = System.Buffers.ArrayPool<byte>.Shared.Rent(SuperDropTlsLine.MaxSendDataBytes);
                        var want = (int)Math.Min(SuperDropTlsLine.MaxSendDataBytes, own - at);
                        var read = await stream.ReadAsync(buffer.AsMemory(0, want), stopReading.Token).ConfigureAwait(false);
                        if (read == 0) throw new SuperDropSendDiskException("The file is shorter than it was listed.");
                        hash.AppendData(buffer, 0, read);
                        await pieces.Writer.WriteAsync((buffer, read, at), stopReading.Token).ConfigureAwait(false);
                        at += read;
                    }
                    if (await stream.ReadAsync(new byte[1], stopReading.Token).ConfigureAwait(false) != 0) throw new SuperDropSendDiskException("The file is longer than it was listed.");
                    pieces.Writer.Complete();
                }
                catch (Exception e) { pieces.Writer.TryComplete(e); }
            }, CancellationToken.None);
            try
            {
                await foreach (var piece in pieces.Reader.ReadAllAsync(cancel).ConfigureAwait(false))
                {
                    try { await Line.WriteDataFrameAsync(piece.Offset, piece.Buffer.AsMemory(0, piece.Length), cancel).ConfigureAwait(false); }
                    finally { System.Buffers.ArrayPool<byte>.Shared.Return(piece.Buffer); }
                    offset = piece.Offset + piece.Length;
                    Progress(piece.Length);
                }
            }
            catch (ChannelClosedException e) when (e.InnerException is not null) { System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(e.InnerException).Throw(); }
            finally { stopReading.Cancel(); await reader.ConfigureAwait(false); }
        }
        if (big is not null)
        {
            foreach (var value in big)
            {
                for (var at = 0; at < value.Length; at += SuperDropTlsLine.MaxSendDataBytes)
                {
                    var piece = Math.Min(SuperDropTlsLine.MaxSendDataBytes, value.Length - at);
                    hash.AppendData(value.AsSpan(at, piece));
                    await Line.WriteDataFrameAsync(offset, value.AsMemory(at, piece), cancel).ConfigureAwait(false);
                    offset += piece;
                    Progress(piece);
                }
            }
        }
        await Line.WriteFramesAsync(SuperDropMessages.Frame(new SuperDropMessage.FileEnd(id, index, Convert.ToHexStringLower(hash.GetHashAndReset()))), cancel).ConfigureAwait(false);
        _outgoing.FilesDone++;
    }

    private readonly SemaphoreSlim _readers = new(2, 2);
    private void Progress(long bytes)
    {
        var total = Interlocked.Add(ref _sentBytes, bytes);
        Interlocked.Exchange(ref _lastProgressTicks, Environment.TickCount64);
        _outgoing.Bytes = Math.Max(_outgoing.Bytes, total); // a bar never goes back over a pause (§13.4 rule 5)
        _outgoing.LastActivity = Options.Clock();
        var now = Environment.TickCount64;
        if (now - _lastRaiseTicks >= 100) { _lastRaiseTicks = now; _outgoing.Raise(); }
    }

    // ---- the end ------------------------------------------------------------------------------------------------------------

    private async ValueTask FinishAsync(SuperDropWireOutcome outcome)
    {
        if (Ended) return;
        Ended = true;
        if (outcome.Kind == SuperDropWireOutcomeKind.Failed && outcome.Failure == SuperDropFailureKind.Version) Engine.RaiseIncompatible(_peer, _peerHello);
        _pumpStop?.Cancel();
        _outgoing.Outcome = outcome;
        _outgoing.State = outcome.Kind switch
        {
            SuperDropWireOutcomeKind.Done => SuperDropOutgoingState.Sent,
            SuperDropWireOutcomeKind.Declined => SuperDropOutgoingState.Declined,
            SuperDropWireOutcomeKind.NoAnswer => SuperDropOutgoingState.NoAnswer,
            SuperDropWireOutcomeKind.CancelledByUser or SuperDropWireOutcomeKind.CancelledByPeer or SuperDropWireOutcomeKind.SenderGaveUp or SuperDropWireOutcomeKind.PeerForgot => SuperDropOutgoingState.Cancelled,
            SuperDropWireOutcomeKind.Paused => SuperDropOutgoingState.Paused,
            _ => SuperDropOutgoingState.Failed,
        };
        _outgoing.Sentence = SuperDropWireOutcomeText.ForSender(outcome, _peer.Name, _prepared.Offer.Size, _outgoing.CurrentFile ?? "");
        if (outcome.Kind == SuperDropWireOutcomeKind.PeerForgot) _outgoing.Sentence = SuperDropResumeText.Forgot(_peer.Name); // before IsFinished: whoever sees the end reads the right words
        _outgoing.TooLargeLimit = outcome.Max;
        _outgoing.WaitSeconds = outcome.Kind == SuperDropWireOutcomeKind.Limited ? outcome.WaitSeconds : null;
        if (outcome.Kind == SuperDropWireOutcomeKind.Done) _outgoing.NamesChanged = _machine.PeerNames;
        _outgoing.IsFinished = outcome.Kind != SuperDropWireOutcomeKind.Paused;
        if (outcome.Kind == SuperDropWireOutcomeKind.Paused) { _outgoing.Sentence = SuperDropResumeText.Paused(_peer.Name); _outgoing.LastContact = Options.Clock(); Engine.OnSendPaused(_outgoing); }
        else Engine.OnSendEnded(_outgoing);
        _outgoing.Raise();
        Engine.NotifyListChanged();
        TransferOver.TrySetResult(outcome);
        var lingers = PairActive && !LineBroken && outcome.Kind is not (SuperDropWireOutcomeKind.NoAnswer or SuperDropWireOutcomeKind.Busy or SuperDropWireOutcomeKind.Limited or SuperDropWireOutcomeKind.Failed);
        if (lingers) { _lingering = true; return; }
        await PairLineEndedAsync().ConfigureAwait(false);
        Over = true;
    }
}

/// <summary>A file the sender cannot read to the end as listed (gone, shorter, longer): the transfer ends with <c>cancel</c> disk.</summary>
internal sealed class SuperDropSendDiskException(string message) : Exception(message);

/// <summary>What the engine keeps of a send that is under way, so the person's Cancel reaches it.</summary>
internal sealed class SuperDropSendHandle
{
    private readonly CancellationTokenSource _cancel = new();
    public CancellationToken Token => _cancel.Token;
    public bool Cancelled { get; private set; }
    public SuperDropSendSession? Session { get; set; }

    public void Cancel()
    {
        Cancelled = true;
        if (Session is { } s) s.PostCancel(); else _cancel.Cancel();
    }
}

/// <summary>Small files and their neighbours in one write (§15.7): about 512 KiB or 64 files.</summary>
internal sealed class SuperDropBatch(SuperDropTlsLine line)
{
    public const int SmallFile = 256 * 1024;
    private const int MaxBytes = 512 * 1024, MaxFiles = 64;
    private readonly MemoryStream _buffer = new();
    private int _files;

    public void Add(byte[] frames) => _buffer.Write(frames);

    public async ValueTask MaybeFlushAsync(CancellationToken cancel)
    {
        _files++;
        if (_buffer.Length >= MaxBytes || _files >= MaxFiles) await FlushAsync(cancel).ConfigureAwait(false);
    }

    public async ValueTask FlushAsync(CancellationToken cancel)
    {
        if (_buffer.Length == 0) return;
        var bytes = _buffer.ToArray();
        _buffer.SetLength(0);
        _files = 0;
        await line.WriteFramesAsync(bytes, cancel).ConfigureAwait(false);
    }
}
