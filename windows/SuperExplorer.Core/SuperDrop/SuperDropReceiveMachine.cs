namespace SuperExplorer.Core.SuperDrop;

public enum SuperDropReceivePhase { AwaitHello, AwaitOffer, Asking, Receiving, Verifying, Finished }

/// <summary>
/// The conversation of the computer that is sent files and folders (§9.3), as a pure machine: events in, actions out. No sockets, no threads, no disk, no clock: timeouts are events and
/// the randomness is handed in. <b>No byte of any file is accepted before the person said yes</b>: <see cref="SuperDropReceivePhase.Receiving"/> is entered only after
/// <see cref="SuperDropReceiveEvent.UserAccepted"/> AND the last list part; a <c>file</c> or a data frame before that ends the transfer as a violation.
/// Not thread-safe: the session feeds it from one place.
/// </summary>
public sealed class SuperDropReceiveMachine
{
    private sealed class LaneState(int file) { public int File = file; public long Bytes; }

    private readonly SuperDropHelloCapabilities _caps;
    private readonly string _helloName, _os;
    private readonly long? _freeBytes, _maxFileSize;
    private readonly SuperDropNameRules _rules;
    private readonly int _destinationLength;
    private readonly ISuperDropRandom _random;
    private readonly Dictionary<int, LaneState> _lanes = [];
    private readonly Dictionary<int, List<int>> _pending = [];
    private readonly HashSet<int> _started = [], _checked = [], _stale = [];
    private readonly HashSet<int> _skipped = [];
    private SuperDropList? _list;
    private bool _acceptedByPerson, _doneSeen, _changeAllowed;
    private int _cursor, _resumePosition, _resumeIndex = -1;
    private long _resumeAt;
    private SuperDropMessage.Hello? _peerHello;

    /// <param name="capabilities">What this computer says in its hello (default none: §9 alone).</param>
    /// <param name="maxFileSize">The biggest file the volume it writes to can hold (null = not known: the write itself will say).</param>
    /// <param name="rules">The name rules of the system it runs on (Windows) and the length of the destination folder's path in that system's units (§11).</param>
    public SuperDropReceiveMachine(string helloName, string os, long? freeBytes, long? maxFileSize = null, SuperDropNameRules? rules = null, int destinationLength = 0,
        SuperDropHelloCapabilities? capabilities = null, ISuperDropRandom? random = null)
    {
        _helloName = helloName;
        _os = os;
        _freeBytes = freeBytes;
        _maxFileSize = maxFileSize;
        _rules = rules ?? SuperDropNameRules.Windows;
        _destinationLength = destinationLength;
        _caps = capabilities ?? SuperDropHelloCapabilities.None;
        _random = random ?? SuperDropSystemRandom.Instance;
    }

    public SuperDropReceivePhase Phase { get; private set; } = SuperDropReceivePhase.AwaitHello;
    public SuperDropMessage.Offer? Offer { get; private set; }
    /// <summary>The list as far as it has arrived (checked entry by entry).</summary>
    public SuperDropList? List => _list;
    /// <summary>Bytes of finished files plus the bytes of the file being written.</summary>
    public long BytesReceived { get; private set; }
    public int FilesDone { get; private set; }
    public int? PeerVersion { get; private set; }
    public SuperDropWireOutcome? Outcome { get; private set; }
    public SuperDropMessage.Hello? PeerHello => _peerHello;
    /// <summary>§13 is agreed: both hellos carried <c>resume</c> and this computer says it. A broken line then pauses the transfer; the session pings from the hello on.</summary>
    public bool ResumeAgreed => _caps.Resume && _peerHello is { CanResume: true };
    /// <summary>How many lines the transfer may use in all (§15.2): the smaller of the two hellos, 1 unless §13 is agreed.</summary>
    public int AgreedLines => ResumeAgreed ? Math.Clamp(Math.Min(_caps.Lines, _peerHello!.Lines), 1, 4) : 1;
    /// <summary>§15.2: the token handed out in <c>accept</c> / <c>go</c>, which an extra line must show. Made when the transfer begins and more than one line is agreed; the session may set its own.</summary>
    public string? LineToken { get; set; }
    /// <summary>Another line joined, so files may arrive in any order and on any line (§15.4). Never goes back.</summary>
    public bool MultiLane { get; private set; }
    /// <summary>This machine continues a transfer (<see cref="Restore"/>); a rule broken after that pauses it instead of removing what is held (§13.4 rule 2).</summary>
    public bool IsRestored { get; private set; }
    /// <summary>List indices of files the receiver will not take (§13.6).</summary>
    public IReadOnlyCollection<int> Skipped => _skipped;
    public IReadOnlySet<int> Checked => _checked;
    /// <summary>The stream bytes the whole transfer will hold: the list's total, changed by <c>change</c> and the skips.</summary>
    public long ExpectedBytes { get; private set; }

    public int? CurrentFile => _lanes.TryGetValue(0, out var l) ? l.File : null;
    public long CurrentBytes => _lanes.TryGetValue(0, out var l) ? l.Bytes : 0;
    /// <summary>The files being written now, every line: list index and bytes of the stream so far (the session's record, §15.6).</summary>
    public IReadOnlyList<(int File, long Bytes)> OpenFiles => _lanes.Values.Select(l => (l.File, l.Bytes)).ToList();
    public bool HasOpenFile => _lanes.Count > 0;
    public int PendingChecks => _pending.Values.Sum(p => p.Count);
    public int? OpenFileOnLane(int lane) => _lanes.TryGetValue(lane, out var l) ? l.File : null;
    /// <summary>What this line still sends is for a file that went to another line (§15.5): the session drops it.</summary>
    public bool IsStale(int lane) => _stale.Contains(lane);
    /// <summary>The person said yes and it is waiting for the rest of the list.</summary>
    public bool IsAcceptPending => _acceptedByPerson && Phase == SuperDropReceivePhase.Asking;

    /// <summary>A broken line is a pause: the transfer was accepted, both computers speak §13, and the line is not in the middle of landing the items.</summary>
    public bool PausesOnLoss => ResumeAgreed && Phase == SuperDropReceivePhase.Receiving;

    /// <summary>What the list changed in the names (null: nothing, or no list yet): what <c>saved</c> tells the sender.</summary>
    public SuperDropNamesReport? NamesReport => _list is { ChangedCount: > 0 } l ? new SuperDropNamesReport(l.ChangedCount, l.Changes) : null;

    /// <summary>Another line joined the transfer (§15): from now on a file may begin on any line, in any order.</summary>
    public void LaneJoined() => MultiLane = true;

    /// <summary>A line other than the first ended with a file open (§15.5): the file is not counted; the sender gives it to another line and it starts over.</summary>
    public void Abandon(int lane)
    {
        if (!_lanes.TryGetValue(lane, out var state)) return;
        _started.Remove(state.File);
        BytesReceived -= state.Bytes;
        _lanes.Remove(lane);
    }

    public IReadOnlyList<SuperDropAction> Handle(SuperDropReceiveEvent e, int lane = 0)
    {
        if (Phase == SuperDropReceivePhase.Finished) return [];
        switch (e.Kind)
        {
            case SuperDropReceiveEventKind.Start: return [new SuperDropAction.Send(_caps.Hello(_helloName, _os))];
            case SuperDropReceiveEventKind.Malformed: return End(SuperDropWireOutcome.FailedProtocol);
            case SuperDropReceiveEventKind.HelloTimeout:
                return Phase is SuperDropReceivePhase.AwaitHello or SuperDropReceivePhase.AwaitOffer ? End(SuperDropWireOutcome.Fail(SuperDropFailureKind.TimedOut)) : [];
            case SuperDropReceiveEventKind.ConnectionClosed:
                if (Phase == SuperDropReceivePhase.Asking) return End(SuperDropWireOutcome.SenderGaveUp);
                return PausesOnLoss ? End(SuperDropWireOutcome.Paused) : End(SuperDropWireOutcome.Fail(SuperDropFailureKind.ConnectionLost));
            case SuperDropReceiveEventKind.AnswerTimeout: return Phase == SuperDropReceivePhase.Asking ? End(SuperDropWireOutcome.NoAnswer) : [];
            case SuperDropReceiveEventKind.IdleTimeout:
                // with §13 agreed the clock is the 15 s of silence: a question whose line is dead is gone with its line (§13.3)
                if (ResumeAgreed && Phase == SuperDropReceivePhase.Asking) return End(SuperDropWireOutcome.SenderGaveUp);
                if (Phase == SuperDropReceivePhase.Receiving && PausesOnLoss) return End(SuperDropWireOutcome.Paused);
                // also while the person has said yes and the rest of the list is still to come: that wait must not be endless either
                return Phase == SuperDropReceivePhase.Receiving || IsAcceptPending
                    ? [new SuperDropAction.Send(new SuperDropMessage.Error("internal", Offer?.Id)), .. End(SuperDropWireOutcome.Fail(SuperDropFailureKind.TimedOut))] : [];
            case SuperDropReceiveEventKind.Received: return ReceiveMessage(e.Message!, lane);
            case SuperDropReceiveEventKind.DataReceived:
            {
                // bytes before accept, outside a file, out of order or past the file's end: a violation. An offset of 2^63 or more is just "out of order".
                if (Phase != SuperDropReceivePhase.Receiving || _list is null || !_lanes.TryGetValue(lane, out var state) || e.Offset > long.MaxValue
                    || (long)e.Offset != state.Bytes || state.Bytes + e.Count > _list.Source(state.File).StreamSize) return End(SuperDropWireOutcome.FailedProtocol);
                state.Bytes += e.Count;
                BytesReceived += e.Count;
                return [];
            }
            case SuperDropReceiveEventKind.UserAccepted:
            {
                if (Phase != SuperDropReceivePhase.Asking || _acceptedByPerson || Offer is null) return [];
                _acceptedByPerson = true;
                return _list?.IsComplete == true ? BeginReceiving(Offer) : []; // the accept goes out with the last part
            }
            case SuperDropReceiveEventKind.DiskFailed:
                return [new SuperDropAction.Send(new SuperDropMessage.Error("disk", Offer?.Id, _lanes.TryGetValue(lane, out var l) ? l.File : CurrentFile)), .. End(SuperDropWireOutcome.Fail(SuperDropFailureKind.Disk))];
            case SuperDropReceiveEventKind.Busy:
                if (Phase != SuperDropReceivePhase.Asking || Offer is null) return [];
                return [new SuperDropAction.Send(new SuperDropMessage.Decline(Offer.Id, SuperDropDeclineReason.Busy)), .. End(SuperDropWireOutcome.Busy)];
            case SuperDropReceiveEventKind.Limited:
                // a stranger asked too often: the same answer as busy, plus how long to wait
                if (Phase != SuperDropReceivePhase.Asking || Offer is null) return [];
                return [new SuperDropAction.Send(new SuperDropMessage.Decline(Offer.Id, SuperDropDeclineReason.Busy, null, e.Wait)), .. End(SuperDropWireOutcome.Busy)];
            case SuperDropReceiveEventKind.UserDeclined:
                if (Phase != SuperDropReceivePhase.Asking || Offer is null) return [];
                return [new SuperDropAction.Send(new SuperDropMessage.Decline(Offer.Id)), .. End(SuperDropWireOutcome.Declined)];
            case SuperDropReceiveEventKind.UserCancelled:
                if (Offer is null || Phase is not (SuperDropReceivePhase.Asking or SuperDropReceivePhase.Receiving or SuperDropReceivePhase.Verifying)) return End(SuperDropWireOutcome.CancelledByUser);
                return [new SuperDropAction.Send(new SuperDropMessage.Cancel(Offer.Id, SuperDropCancelReason.Person)), .. End(SuperDropWireOutcome.CancelledByUser)];
            case SuperDropReceiveEventKind.FileChecked:
            {
                if (Phase != SuperDropReceivePhase.Receiving || !_pending.TryGetValue(lane, out var queue) || queue.Count == 0 || Offer is null) return [];
                var file = queue[0];
                queue.RemoveAt(0);
                if (!e.Flag) return [new SuperDropAction.Send(new SuperDropMessage.Error("checksum", Offer.Id, file)), .. End(SuperDropWireOutcome.Fail(SuperDropFailureKind.Checksum))];
                FilesDone++;
                _checked.Add(file);
                return _doneSeen && IsComplete ? BeginVerifying() : [];
            }
            case SuperDropReceiveEventKind.Verified:
                if (Phase != SuperDropReceivePhase.Verifying || Offer is null) return [];
                if (e.Flag) return [new SuperDropAction.Send(new SuperDropMessage.Saved(Offer.Id, NamesReport)), .. End(SuperDropWireOutcome.Done)];
                return [new SuperDropAction.Send(new SuperDropMessage.Error("disk", Offer.Id)), .. End(SuperDropWireOutcome.Fail(SuperDropFailureKind.Disk))];
            default: return [];
        }
    }

    private IReadOnlyList<SuperDropAction> BeginReceiving(SuperDropMessage.Offer offer)
    {
        Phase = SuperDropReceivePhase.Receiving;
        ExpectedBytes = _list?.TotalSize ?? 0;
        if (LineToken is null && AgreedLines > 1) LineToken = SuperDropLaneRegistry.NewToken(_random);
        return [new SuperDropAction.Send(new SuperDropMessage.Accept(offer.Id, AgreedLines > 1 ? LineToken : null)), new SuperDropAction.BeginWriting(offer)];
    }

    /// <summary>Every file of the list is whole and checked and no line has a file open.</summary>
    private bool IsComplete => _list is { } l && _lanes.Count == 0 && PendingChecks == 0 && FilesDone + _skipped.Count == l.FileCount && BytesReceived == ExpectedBytes;

    /// <summary>Every file has been received to its end (some may still be being checked).</summary>
    private bool IsAllReceived => _list is { } l && _lanes.Count == 0 && FilesDone + PendingChecks + _skipped.Count == l.FileCount && BytesReceived == ExpectedBytes;

    private IReadOnlyList<SuperDropAction> BeginVerifying()
    {
        Phase = SuperDropReceivePhase.Verifying;
        return [new SuperDropAction.Verify()];
    }

    private IReadOnlyList<SuperDropAction> ReceiveMessage(SuperDropMessage message, int lane)
    {
        var offerId = Offer?.Id;
        switch (Phase, message)
        {
            case (SuperDropReceivePhase.AwaitHello, SuperDropMessage.Hello hello):
            {
                if (_caps.Choose(hello.Versions) is not { } version) return [new SuperDropAction.Send(new SuperDropMessage.Error("version")), .. End(SuperDropWireOutcome.Fail(SuperDropFailureKind.Version))];
                PeerVersion = version;
                _peerHello = hello;
                Phase = SuperDropReceivePhase.AwaitOffer;
                return [];
            }
            case (SuperDropReceivePhase.AwaitOffer, SuperDropMessage.Offer offer):
            {
                Offer = offer;
                // a file the volume can never hold is the more specific reason, so it is said before "not enough space"
                if (_maxFileSize is { } max && offer.Largest > max)
                    return [new SuperDropAction.Ask(offer, false, max), new SuperDropAction.Send(new SuperDropMessage.Decline(offer.Id, SuperDropDeclineReason.Size, max)), .. End(SuperDropWireOutcome.TooLarge(max))];
                if (!SuperDropReceiving.HasRoom(offer.Size, _freeBytes))
                    return [new SuperDropAction.Ask(offer, false), new SuperDropAction.Send(new SuperDropMessage.Decline(offer.Id, SuperDropDeclineReason.Space)), .. End(SuperDropWireOutcome.NoSpace)];
                _list = new SuperDropList(offer, _rules, _destinationLength);
                Phase = SuperDropReceivePhase.Asking;
                return [new SuperDropAction.Ask(offer, true)];
            }
            case (SuperDropReceivePhase.Asking, SuperDropMessage.ListPart part) when part.Id == offerId:
            {
                if (_list is not { IsComplete: false } current) return End(SuperDropWireOutcome.FailedProtocol);
                if (current.Add(part.Part, part.Entries, part.Last) is not null) return End(SuperDropWireOutcome.FailedProtocol);
                // a sender may have said nothing (or less) about its biggest file: the list itself is the proof
                if (part.Last && _maxFileSize is { } max && current.LargestFile > max && Offer is { } o)
                    return [new SuperDropAction.Send(new SuperDropMessage.Decline(o.Id, SuperDropDeclineReason.Size, max)), .. End(SuperDropWireOutcome.TooLarge(max))];
                if (part.Last && _acceptedByPerson && Offer is { } offer) return BeginReceiving(offer);
                return [];
            }
            case (SuperDropReceivePhase.Asking or SuperDropReceivePhase.Receiving or SuperDropReceivePhase.Verifying, SuperDropMessage.Cancel c) when c.Id == offerId:
                return End(SuperDropWireOutcome.CancelledByPeer);
            case (SuperDropReceivePhase.Receiving, SuperDropMessage.File f) when f.Id == offerId: return ReceiveFile(f, lane);
            case (SuperDropReceivePhase.Receiving, SuperDropMessage.Change change) when change.Id == offerId: return ReceiveChange(change);
            case (SuperDropReceivePhase.Receiving, SuperDropMessage.FileEnd end) when end.Id == offerId:
            {
                if (_stale.Contains(lane) && !_lanes.ContainsKey(lane)) return []; // the end of a file that was given to another line
                if (_list is null || !_lanes.TryGetValue(lane, out var state) || state.File != end.Index) return End(SuperDropWireOutcome.FailedProtocol);
                var file = state.File;
                if (state.Bytes != _list.Source(file).StreamSize)
                    return [new SuperDropAction.Send(new SuperDropMessage.Error("size", end.Id, end.Index)), .. End(SuperDropWireOutcome.Fail(SuperDropFailureKind.Checksum))];
                _lanes.Remove(lane);
                if (!_pending.TryGetValue(lane, out var queue)) _pending[lane] = queue = [];
                queue.Add(file);
                return [new SuperDropAction.CheckFile(end.Index, end.Sha256)];
            }
            case (SuperDropReceivePhase.Receiving, SuperDropMessage.Done done) when done.Id == offerId:
                if (IsComplete) return BeginVerifying();
                // the files are checked off the line's queue, and on several lines the others' last files may still be on their way (§15.4): verify when the last one is checked
                if (_doneSeen) return []; // a `done` said again on another line (§15.5)
                if (!(MultiLane || IsAllReceived)) return Violation();
                _doneSeen = true;
                return [];
            case (_, SuperDropMessage.Ping): return [];
            case (_, SuperDropMessage.Error error): return End(SuperDropWireOutcome.Fail(SuperDropFailureKind.PeerError, error.Code));
            default: return Violation();
        }
    }

    private IReadOnlyList<SuperDropAction> ReceiveFile(SuperDropMessage.File f, int lane)
    {
        if (_lanes.ContainsKey(lane) || _list is null) return Violation();
        var list = _list;
        _stale.Remove(lane);
        _changeAllowed = false;
        var taken = new List<SuperDropAction>();
        var index = f.Index;
        var at = f.At;
        if (MultiLane)
        {
            // §15.4: on several lines the files go out in the sender's own order, so any file that was not begun and is not skipped may be next
            if (index < _resumePosition || index >= list.Count || list.Source(index).Kind != SuperDropEntryKind.File || _skipped.Contains(index)) return Violation();
            if (_started.Contains(index) && (_checked.Contains(index) || _pending.Values.Any(p => p.Contains(index))))
            {
                // §15.5: the sender gives a file again that a lost line may or may not have finished: it is whole here already, so what this line sends for it is ignored
                if (at != 0) return Violation();
                _stale.Add(lane);
                return [];
            }
            if (_started.Contains(index))
            {
                // §15.5: the sender gives a file that was open on a line it lost to this line, and the receiver has not noticed that line is gone yet: the file starts over here
                var other = _lanes.Where(l => l.Value.File == index && l.Key != lane).Select(l => (int?)l.Key).FirstOrDefault();
                if (at != 0 || other is null) return Violation();
                Abandon(other.Value);
                _stale.Add(other.Value);
                taken.Add(new SuperDropAction.DropOpenFile(other.Value));
            }
        }
        else
        {
            while (_cursor < list.Count && (list.Source(_cursor).Kind != SuperDropEntryKind.File || _skipped.Contains(_cursor))) _cursor++; // the next file entry
            if (_cursor >= list.Count || _cursor != index) return Violation();
        }
        // `at` is 0, or (for the first file after a resume only) exactly the byte the receiver said it holds (§13.4 rule 2)
        if (!(at == 0 || (index == _resumeIndex && at == _resumeAt))) return Violation();
        if (index == _resumeIndex && at == 0 && _resumeAt > 0) BytesReceived -= _resumeAt; // the file starts over: what it held is not counted any more
        if (index == _resumeIndex) _resumeIndex = -1;
        _cursor = Math.Max(_cursor, index + 1);
        _started.Add(index);
        _lanes[lane] = new LaneState(index) { Bytes = at };
        taken.Add(new SuperDropAction.OpenFile(index, at));
        return taken;
    }

    private IReadOnlyList<SuperDropAction> ReceiveChange(SuperDropMessage.Change change)
    {
        if (!_changeAllowed || _list is null) return Violation();
        var list = _list;
        _changeAllowed = false;
        var skip = new List<SuperDropSkip>();
        long growth = 0;
        var seen = new HashSet<int>();
        foreach (var c in change.Files)
        {
            // only files that are not whole yet, listed once, in order: a sender that says otherwise is lying
            if (c.Index < 0 || c.Index >= list.Count || list.Source(c.Index).Kind != SuperDropEntryKind.File || c.Index < _resumePosition || _skipped.Contains(c.Index) || !seen.Add(c.Index))
                return Violation();
            var entry = list.Source(c.Index);
            var newStream = c.Size + (entry.Mac?.Big.Sum(b => b.Size) ?? 0);
            var delta = newStream - entry.StreamSize;
            if (_maxFileSize is { } max && c.Size > max) skip.Add(new SuperDropSkip(c.Index, SuperDropDeclineReason.Size, max));
            else if (delta > 0 && !SuperDropReceiving.HasRoom(growth + delta, _freeBytes)) skip.Add(new SuperDropSkip(c.Index, SuperDropDeclineReason.Space));
            else
            {
                growth += Math.Max(0, delta);
                list.ChangeSize(c.Index, c.Size);
                ExpectedBytes += delta;
                if (c.Index == _resumeIndex && _resumeAt > 0) // a file that changed starts over (the sender says `at` 0)
                {
                    BytesReceived -= _resumeAt;
                    _resumeAt = 0;
                }
                continue;
            }
            // the receiver will not take it: it is neither written nor counted
            _skipped.Add(c.Index);
            ExpectedBytes -= entry.StreamSize;
            if (c.Index == _resumeIndex && _resumeAt > 0) BytesReceived -= _resumeAt;
        }
        var actions = skip.Select(s => (SuperDropAction)new SuperDropAction.RemoveFile(s.Index)).ToList();
        actions.Add(new SuperDropAction.Send(new SuperDropMessage.Go(change.Id, skip, AgreedLines > 1 ? LineToken : null)));
        return actions;
    }

    private IReadOnlyList<SuperDropAction> End(SuperDropWireOutcome outcome)
    {
        Phase = SuperDropReceivePhase.Finished;
        Outcome = outcome;
        return [new SuperDropAction.Finish(outcome)];
    }

    /// <summary>A rule of the rule book was broken. After a resume the data is trusted more than the line: the transfer is paused, not removed (§13.4 rule 2).</summary>
    private IReadOnlyList<SuperDropAction> Violation()
    {
        if (IsRestored && Offer is { } offer) return [new SuperDropAction.Send(new SuperDropMessage.Error("protocol", offer.Id)), .. End(SuperDropWireOutcome.Paused)];
        return End(SuperDropWireOutcome.FailedProtocol);
    }

    /// <summary>
    /// Continue a transfer that was accepted before (§13.4): the machine is made in the state it was in when the line broke and answers <c>have</c>. The hello of the sender must have
    /// been read: hand it in as <paramref name="peerHello"/> (the line's own hello), because a restored machine only pauses on a broken line when §13 is agreed. <paramref name="list"/> is complete and checked; <paramref name="next"/> is the list
    /// index of the first file entry that is not whole and checked, <paramref name="at"/> how many of its own bytes are held.
    /// </summary>
    public IReadOnlyList<SuperDropAction> Restore(SuperDropMessage.Offer offer, SuperDropList list, int next, long at, int filesDone, long bytes, ISet<int> skipped, long expected, SuperDropMessage.Hello? peerHello = null)
    {
        if (peerHello is not null) { _peerHello = peerHello; PeerVersion = _caps.Choose(peerHello.Versions); }
        Offer = offer;
        _list = list;
        Phase = SuperDropReceivePhase.Receiving;
        _acceptedByPerson = true;
        IsRestored = true;
        _cursor = next;
        _resumePosition = next;
        _resumeIndex = next < list.Count ? next : -1;
        _resumeAt = at;
        FilesDone = filesDone;
        BytesReceived = bytes;
        _skipped.Clear();
        foreach (var s in skipped) _skipped.Add(s);
        ExpectedBytes = expected;
        _lanes.Clear();
        _pending.Clear();
        _stale.Clear();
        _started.Clear();
        _checked.Clear();
        _doneSeen = false;
        _changeAllowed = true;
        return [new SuperDropAction.Send(new SuperDropMessage.Have(offer.Id, next, at))];
    }
}
