namespace SuperExplorer.Core.SuperDrop;

public enum SuperDropSendPhase { AwaitHello, AwaitAnswer, AwaitHave, AwaitGo, Sending, AwaitSaved, Finished }

/// <summary>What a resume needs to know of the list to check the receiver's <c>have</c> (§13.4 rule 2): for every list entry, is it a file and how big.</summary>
public sealed record SuperDropSendShape(IReadOnlyList<bool> IsFile, IReadOnlyList<long> Size);

/// <summary>
/// The conversation of the computer that sends (§9.3), as a pure machine. The offer and the list are ready (the walk is done) when the machine is made; the session sends the parts of
/// the list right after the offer (<see cref="SuperDropAction.SendList"/>, then feeds <see cref="SuperDropSendEvent.ListSent"/>) and the files after the accept (<see cref="SuperDropAction.BeginSending"/>).
/// <b>No file byte before accept</b>: <see cref="SuperDropAction.BeginSending"/> is emitted only on an <c>accept</c> (or a <c>go</c> / clean <c>have</c> of a resume) that came in the right phase.
/// </summary>
public sealed class SuperDropSendMachine
{
    private readonly SuperDropHelloCapabilities _caps;
    private readonly string _helloName, _os;
    private readonly SuperDropSendShape? _shape;
    private readonly bool _unanswered;
    private SuperDropMessage.Hello? _peerHello;
    private bool _listSent;

    /// <param name="resuming">Resume (§13.4): the conversation starts with <c>resume</c> instead of <c>offer</c>; the shape checks the receiver's answer.</param>
    /// <param name="unanswered">A resume of a transfer that was never seen accepted (§13.3): the receiver's <c>unknown</c> then means "no answer", not "it forgot".</param>
    /// <param name="requireListSent">Rule 4: an <c>accept</c> that comes before the last list part was sent is a violation. The session must feed <see cref="SuperDropSendEvent.ListSent"/>; set false only for a test that has no line.</param>
    public SuperDropSendMachine(SuperDropMessage.Offer offer, string helloName, string os, SuperDropSendShape? resuming = null, bool unanswered = false,
        SuperDropHelloCapabilities? capabilities = null, bool requireListSent = true)
    {
        Offer = offer;
        _helloName = helloName;
        _os = os;
        _shape = resuming;
        _unanswered = unanswered && resuming is not null;
        _caps = capabilities ?? SuperDropHelloCapabilities.None;
        RequireListSent = requireListSent;
    }

    public SuperDropMessage.Offer Offer { get; }
    public SuperDropSendPhase Phase { get; private set; } = SuperDropSendPhase.AwaitHello;
    public SuperDropWireOutcome? Outcome { get; private set; }
    public int? PeerVersion { get; private set; }
    public SuperDropMessage.Hello? PeerHello => _peerHello;
    public bool RequireListSent { get; }
    /// <summary>What the receiver said it changed in the names (from its <c>saved</c>; null = nothing, or it did not say).</summary>
    public SuperDropNamesReport? PeerNames { get; private set; }
    /// <summary>§15.2: the token of an extra line, from the receiver's <c>accept</c> / <c>go</c> (null when it did not give one, or §13 is not agreed).</summary>
    public string? LineToken { get; private set; }
    /// <summary>How many lines the transfer may use in all (§15.2): the smaller of the two hellos, 1 unless §13 is agreed and the receiver gave a token.</summary>
    public int AgreedLines => ResumeAgreed && LineToken is not null ? Math.Clamp(Math.Min(_caps.Lines, _peerHello!.Lines), 1, 4) : 1;
    /// <summary>§13 is agreed: both hellos carried <c>resume</c> and this computer says it. A broken line pauses the transfer; the session pings from the hello on.</summary>
    public bool ResumeAgreed => _caps.Resume && _peerHello is { CanResume: true };
    /// <summary>§14.8: the <c>wait</c> the other computer's <c>error busy</c> carried (set by the session before the message is handled).</summary>
    public int? BusyWait { get; set; }
    /// <summary>After <c>have</c>: the list index of the first file still to send and the offset in it; <c>go.skip</c>: the files the receiver will not take.</summary>
    public int Next { get; private set; }
    public long At { get; private set; }
    public IReadOnlyList<SuperDropSkip> Skipped { get; private set; } = [];
    /// <summary>A line that breaks while the answer is awaited cannot tell whether the person said yes: with the transfer written down (§13.3) it pauses and asks to resume like any other break. Set by the session once the record is on disk.</summary>
    public bool HoldsRecord { get; set; }
    public bool IsResuming => _shape is not null;

    private bool PausesOnLoss => ResumeAgreed && Phase is SuperDropSendPhase.Sending or SuperDropSendPhase.AwaitSaved or SuperDropSendPhase.AwaitHave or SuperDropSendPhase.AwaitGo;

    public IReadOnlyList<SuperDropAction> Handle(SuperDropSendEvent e)
    {
        if (Phase == SuperDropSendPhase.Finished) return [];
        switch (e.Kind)
        {
            case SuperDropSendEventKind.Start: return [new SuperDropAction.Send(_caps.Hello(_helloName, _os))];
            case SuperDropSendEventKind.WrongComputer:
                // a resume attempt that reached another computer is an attempt that failed, not the end of the transfer (§13.7)
                return _shape is not null ? End(SuperDropWireOutcome.Paused) : End(SuperDropWireOutcome.Fail(SuperDropFailureKind.WrongComputer));
            case SuperDropSendEventKind.DiskFailed:
                return Phase is SuperDropSendPhase.Sending or SuperDropSendPhase.AwaitHave or SuperDropSendPhase.AwaitGo
                    ? [new SuperDropAction.Send(new SuperDropMessage.Cancel(Offer.Id, SuperDropCancelReason.Disk)), .. End(SuperDropWireOutcome.Fail(SuperDropFailureKind.Disk))]
                    : End(SuperDropWireOutcome.Fail(SuperDropFailureKind.Disk));
            case SuperDropSendEventKind.Malformed: return End(SuperDropWireOutcome.FailedProtocol);
            case SuperDropSendEventKind.HelloTimeout:
                if (Phase != SuperDropSendPhase.AwaitHello) return [];
                return _shape is not null ? End(SuperDropWireOutcome.Paused) : End(SuperDropWireOutcome.Fail(SuperDropFailureKind.TimedOut));
            case SuperDropSendEventKind.AnswerTimeout: return Phase == SuperDropSendPhase.AwaitAnswer ? End(SuperDropWireOutcome.NoAnswer) : [];
            case SuperDropSendEventKind.IdleTimeout:
                if (PausesOnLoss) return End(SuperDropWireOutcome.Paused);
                // with §13 agreed a dead line while the answer is awaited is a pause when the transfer is written down (§13.3), else no answer
                if (ResumeAgreed && Phase == SuperDropSendPhase.AwaitAnswer) return HoldsRecord ? End(SuperDropWireOutcome.Paused) : End(SuperDropWireOutcome.NoAnswer);
                return Phase is SuperDropSendPhase.Sending or SuperDropSendPhase.AwaitSaved
                    ? [new SuperDropAction.Send(new SuperDropMessage.Cancel(Offer.Id)), .. End(SuperDropWireOutcome.Fail(SuperDropFailureKind.TimedOut))] : [];
            case SuperDropSendEventKind.ConnectionClosed:
                // the receiver closes the line when its question runs out (§9.3 rule 9): to the sender that is "no answer", unless the transfer is written down:
                // then the answer may have been said, and `resume` finds out (§13.3)
                if (Phase == SuperDropSendPhase.AwaitAnswer) return HoldsRecord ? End(SuperDropWireOutcome.Paused) : End(SuperDropWireOutcome.NoAnswer);
                // a resume attempt that never got through (the computer is not there yet) is just another pause (§13.7)
                if (_shape is not null && Phase is SuperDropSendPhase.AwaitHello or SuperDropSendPhase.AwaitHave or SuperDropSendPhase.AwaitGo) return End(SuperDropWireOutcome.Paused);
                return PausesOnLoss ? End(SuperDropWireOutcome.Paused) : End(SuperDropWireOutcome.Fail(SuperDropFailureKind.ConnectionLost));
            case SuperDropSendEventKind.ListSent: _listSent = true; return [];
            case SuperDropSendEventKind.ChangesChecked:
            {
                if (Phase != SuperDropSendPhase.AwaitHave || _shape is null) return [];
                if (e.Changes is not { Count: > 0 } changes)
                {
                    Phase = SuperDropSendPhase.Sending;
                    return [new SuperDropAction.BeginSending()];
                }
                Phase = SuperDropSendPhase.AwaitGo;
                return [new SuperDropAction.Send(new SuperDropMessage.Change(Offer.Id, changes))];
            }
            case SuperDropSendEventKind.UserCancelled:
                return Phase == SuperDropSendPhase.AwaitHello ? End(SuperDropWireOutcome.CancelledByUser)
                    : [new SuperDropAction.Send(new SuperDropMessage.Cancel(Offer.Id, SuperDropCancelReason.Person)), .. End(SuperDropWireOutcome.CancelledByUser)];
            case SuperDropSendEventKind.AllSent:
                if (Phase != SuperDropSendPhase.Sending) return [];
                Phase = SuperDropSendPhase.AwaitSaved;
                return [new SuperDropAction.Send(new SuperDropMessage.Done(Offer.Id))];
            case SuperDropSendEventKind.Received: return ReceiveMessage(e.Message!);
            default: return [];
        }
    }

    private IReadOnlyList<SuperDropAction> ReceiveMessage(SuperDropMessage message)
    {
        switch (Phase, message)
        {
            case (SuperDropSendPhase.AwaitHello, SuperDropMessage.Hello hello):
            {
                if (_caps.Choose(hello.Versions) is not { } version) return [new SuperDropAction.Send(new SuperDropMessage.Error("version")), .. End(SuperDropWireOutcome.Fail(SuperDropFailureKind.Version))];
                PeerVersion = version;
                _peerHello = hello;
                if (_shape is not null)
                {
                    // a continuation: the other computer must speak §13 (else it cannot hold the transfer: it never held one for us)
                    if (!ResumeAgreed) return End(SuperDropWireOutcome.PeerForgot);
                    Phase = SuperDropSendPhase.AwaitHave;
                    return [new SuperDropAction.Send(new SuperDropMessage.Resume(Offer.Id))];
                }
                Phase = SuperDropSendPhase.AwaitAnswer;
                return [new SuperDropAction.Send(Offer), new SuperDropAction.SendList()];
            }
            case (SuperDropSendPhase.AwaitHave, SuperDropMessage.Have have) when have.Id == Offer.Id:
            {
                // the receiver's word is checked, never trusted (§13.4 rule 2): a `have` that makes no sense pauses the transfer, it does not resend everything
                if (_shape is null || have.Next < 0 || have.Next > _shape.IsFile.Count || have.At < 0) return End(SuperDropWireOutcome.Paused);
                if (have.Next == _shape.IsFile.Count) { if (have.At != 0) return End(SuperDropWireOutcome.Paused); }
                else if (!_shape.IsFile[have.Next] || have.At > _shape.Size[have.Next]) return End(SuperDropWireOutcome.Paused);
                Next = have.Next;
                At = have.At;
                return [new SuperDropAction.CheckChanges(have.Next, have.At)];
            }
            case (SuperDropSendPhase.AwaitHave, SuperDropMessage.Saved saved) when saved.Id == Offer.Id:
                PeerNames = saved.Names;
                return End(SuperDropWireOutcome.Done);
            case (SuperDropSendPhase.AwaitGo, SuperDropMessage.Go go) when go.Id == Offer.Id:
                LineToken = go.Token;
                Skipped = go.Skip;
                Phase = SuperDropSendPhase.Sending;
                return [new SuperDropAction.BeginSending()];
            case (SuperDropSendPhase.AwaitAnswer, SuperDropMessage.Accept accept) when accept.Id == Offer.Id:
                // §9.3 rule 4: an accept that comes before the last part was sent has nothing to do with it: the connection is closed
                if (RequireListSent && !_listSent) return End(SuperDropWireOutcome.FailedProtocol);
                LineToken = accept.Token;
                Phase = SuperDropSendPhase.Sending;
                return [new SuperDropAction.BeginSending()];
            case (SuperDropSendPhase.AwaitAnswer, SuperDropMessage.Decline decline) when decline.Id == Offer.Id:
                return decline.Reason switch
                {
                    SuperDropDeclineReason.Space => End(SuperDropWireOutcome.NoSpace),
                    SuperDropDeclineReason.Busy => End(decline.Wait is { } w ? SuperDropWireOutcome.Limited(w) : SuperDropWireOutcome.Busy),
                    SuperDropDeclineReason.Size => End(SuperDropWireOutcome.TooLarge(decline.Max)),
                    _ => End(SuperDropWireOutcome.Declined),
                };
            case (SuperDropSendPhase.AwaitAnswer or SuperDropSendPhase.Sending or SuperDropSendPhase.AwaitSaved or SuperDropSendPhase.AwaitHave or SuperDropSendPhase.AwaitGo, SuperDropMessage.Cancel cancel)
                when cancel.Id == Offer.Id:
                return End(SuperDropWireOutcome.CancelledByPeer);
            case (SuperDropSendPhase.AwaitSaved, SuperDropMessage.Saved saved) when saved.Id == Offer.Id:
                PeerNames = saved.Names;
                return End(SuperDropWireOutcome.Done);
            case (_, SuperDropMessage.Ping): return [];
            case (_, SuperDropMessage.Error error):
                switch (error.Code)
                {
                    case "unknown":
                        // for a transfer that was never seen accepted, "I do not hold it" is what an unanswered or declined question looks like (§13.3)
                        if (_shape is not null) return End(_unanswered ? SuperDropWireOutcome.NoAnswer : SuperDropWireOutcome.PeerForgot);
                        return End(SuperDropWireOutcome.Fail(SuperDropFailureKind.PeerError, error.Code));
                    case "later": return _shape is not null ? End(SuperDropWireOutcome.Paused) : End(SuperDropWireOutcome.Fail(SuperDropFailureKind.PeerError, error.Code));
                    case "space": return End(SuperDropWireOutcome.NoSpace);
                    case "busy": return End(BusyWait is { } w ? SuperDropWireOutcome.Limited(w) : SuperDropWireOutcome.Busy);
                    case "version": return End(SuperDropWireOutcome.Fail(SuperDropFailureKind.Version));
                    default: return End(SuperDropWireOutcome.Fail(SuperDropFailureKind.PeerError, error.Code));
                }
            default: return End(SuperDropWireOutcome.FailedProtocol);
        }
    }

    private IReadOnlyList<SuperDropAction> End(SuperDropWireOutcome outcome)
    {
        Phase = SuperDropSendPhase.Finished;
        Outcome = outcome;
        return [new SuperDropAction.Finish(outcome)];
    }
}
