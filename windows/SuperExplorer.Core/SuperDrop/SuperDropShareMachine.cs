namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// How a share ended. <see cref="PasswordSent"/> is the one number that may be shown or kept: whether the password left the sharer (never the password,
/// never its length).
/// </summary>
public sealed record SuperDropShareOutcome(SuperDropShareOutcome.OutcomeKind Kind, SuperDropShareOutcome.NotSentReason? Reason = null, SuperDropWifiJoinFailure? Failure = null)
{
    public enum NotSentReason
    {
        /// <summary>This side's person said no.</summary>
        DeclinedByMe,
        /// <summary>The other side's person said no.</summary>
        DeclinedByThem,
        /// <summary>The codes did not match, or the other side did not open its commitment.</summary>
        PairingFailed,
        TimedOut,
        /// <summary>The channel ended before the password was written.</summary>
        ChannelBroken,
        /// <summary>The other side broke the rules of §21.</summary>
        ProtocolError,
        /// <summary>The password message was wrong (a name or kind that is not the offer, a password of a wrong shape).</summary>
        BadPassword,
    }

    public enum OutcomeKind
    {
        /// <summary>The joiner joined (the sharer was told so).</summary>
        Joined,
        /// <summary>The password never left the sharer.</summary>
        NotSent,
        /// <summary>The password arrived and joining did not work.</summary>
        JoinFailed,
        /// <summary>Sharer only: the password was written and nothing more was heard (no answer, or the channel ended).</summary>
        SentUnconfirmed,
    }

    public static SuperDropShareOutcome Joined => new(OutcomeKind.Joined);
    public static SuperDropShareOutcome NotSent(NotSentReason reason) => new(OutcomeKind.NotSent, reason);
    public static SuperDropShareOutcome JoinFailed(SuperDropWifiJoinFailure failure) => new(OutcomeKind.JoinFailed, null, failure);
    public static SuperDropShareOutcome SentUnconfirmed => new(OutcomeKind.SentUnconfirmed);

    public bool PasswordSent => Kind != OutcomeKind.NotSent;
    public bool Succeeded => Kind == OutcomeKind.Joined;
}

public abstract record SuperDropShareEvent
{
    /// <summary>Sharer: the channel is up; offer and begin the code.</summary>
    public sealed record Start : SuperDropShareEvent;
    public sealed record Received(SuperDropSharePlain Message) : SuperDropShareEvent;
    /// <summary>Sharer: "They match" / "They don't match". Joiner: "Join" / "Not Now".</summary>
    public sealed record Press(bool Ok) : SuperDropShareEvent;
    /// <summary>Joiner: the join this side asked for has ended (null = joined).</summary>
    public sealed record JoinResult(SuperDropWifiJoinFailure? Failure) : SuperDropShareEvent;
    public sealed record Timeout : SuperDropShareEvent;
    public sealed record Closed : SuperDropShareEvent;
}

public abstract record SuperDropShareAction
{
    public sealed record Send(SuperDropSharePlain Message) : SuperDropShareAction;
    /// <summary>Joiner: what is being offered (shown with the code).</summary>
    public sealed record ShowOffer(SuperDropWifiOffer Offer) : SuperDropShareAction;
    public sealed record ShowCode(string Text) : SuperDropShareAction;
    /// <summary>Joiner: join with this; whoever runs it wipes the secret afterwards (the machine does too, at the end).</summary>
    public sealed record Join(SuperDropWifiPayload Payload) : SuperDropShareAction;
    public sealed record Finish(SuperDropShareOutcome Outcome) : SuperDropShareAction;
}

/// <summary>
/// One Wi-Fi share as a pure machine on top of the sealed channel (§21.6): the offer, the code and the two presses, and only then the password.
/// Events in, actions out; the clock and the radio are the caller's. <b>The password leaves the sharer only on the pairing's "trusted".</b>
/// </summary>
public sealed class SuperDropShareMachine
{
    public enum Roles { Sharer, Joiner }
    public enum Phases
    {
        Idle,
        /// <summary>The offer is out or in, the code is being compared.</summary>
        Pairing,
        /// <summary>Joiner: both pressed; the password is awaited.</summary>
        AwaitSecret,
        /// <summary>Sharer: the password is written; its acknowledgement is awaited.</summary>
        AwaitAck,
        /// <summary>Sharer: acknowledged; the result of the join is awaited. Joiner: joining.</summary>
        AwaitJoin,
        Finished,
    }

    public Roles Role { get; }
    public Phases Phase { get; private set; } = Phases.Idle;
    public SuperDropShareOutcome? Outcome { get; private set; }
    public SuperDropWifiOffer? Offer { get; private set; }
    public string? Code => _pairing.Code;
    public bool PasswordWritten { get; private set; }
    private readonly ISuperDropSharePairing _pairing;
    private readonly SuperDropWifiSecret? _secret;
    private SuperDropWifiSecret? _received;

    /// <summary>The sharer: the offer and the secret (what the person typed) are fixed; the sharer opens the pairing (it is the initiator).</summary>
    public SuperDropShareMachine(SuperDropWifiOffer offer, SuperDropWifiSecret secret, SuperDropId me, SuperDropId peer, byte[]? nonce = null, ISuperDropSharePairing? pairing = null)
    {
        Role = Roles.Sharer;
        Offer = offer;
        _secret = secret;
        _pairing = pairing ?? new SuperDropSharePairingAdapter(true, me, peer, nonce);
    }

    /// <summary>The joiner: it learns the offer from the sharer (it is the pairing's responder).</summary>
    public SuperDropShareMachine(SuperDropId me, SuperDropId peer, byte[]? nonce = null, ISuperDropSharePairing? pairing = null)
    {
        Role = Roles.Joiner;
        _pairing = pairing ?? new SuperDropSharePairingAdapter(false, me, peer, nonce);
    }

    public bool IsFinished => Phase == Phases.Finished;

    public IReadOnlyList<SuperDropShareAction> Handle(SuperDropShareEvent @event)
    {
        if (Phase == Phases.Finished) return [];
        switch (@event)
        {
            case SuperDropShareEvent.Start:
                if (Role != Roles.Sharer || Phase != Phases.Idle || Offer is null) return [];
                Phase = Phases.Pairing;
                return [new SuperDropShareAction.Send(new SuperDropSharePlain.Offer(Offer)), .. Map(_pairing.Start())];
            case SuperDropShareEvent.Press press:
                return Phase == Phases.Pairing ? Map(_pairing.Press(press.Ok)) : [];
            case SuperDropShareEvent.Received received:
                return Receive(received.Message);
            case SuperDropShareEvent.JoinResult join:
                if (Role != Roles.Joiner || Phase != Phases.AwaitJoin) return [];
                return [new SuperDropShareAction.Send(new SuperDropSharePlain.Joined(join.Failure)), .. End(join.Failure is { } f ? SuperDropShareOutcome.JoinFailed(f) : SuperDropShareOutcome.Joined)];
            case SuperDropShareEvent.Timeout:
                return EndedBy(SuperDropShareOutcome.NotSentReason.TimedOut);
            case SuperDropShareEvent.Closed:
                return EndedBy(SuperDropShareOutcome.NotSentReason.ChannelBroken);
            default:
                return [];
        }
    }

    private List<SuperDropShareAction> Map(IReadOnlyList<SharePairingAction> actions)
    {
        var output = new List<SuperDropShareAction>();
        foreach (var action in actions)
        {
            switch (action)
            {
                case SharePairingAction.Send send: output.Add(new SuperDropShareAction.Send(new SuperDropSharePlain.Pair(send.Message))); break;
                case SharePairingAction.ShowCode code:
                    if (Role == Roles.Joiner && Offer is { } offer) output.Add(new SuperDropShareAction.ShowOffer(offer));
                    output.Add(new SuperDropShareAction.ShowCode(code.Text));
                    break;
                case SharePairingAction.Finish finish:
                    switch (finish.Result.Kind)
                    {
                        case SharePairingResultKind.Trusted:
                            if (Role == Roles.Sharer)
                            {
                                // **Both people pressed: only now does the password leave** (§21.6).
                                if (Offer is { } o && _secret is { } s)
                                {
                                    Phase = Phases.AwaitAck;
                                    PasswordWritten = true;
                                    output.Add(new SuperDropShareAction.Send(new SuperDropSharePlain.Secret(new SuperDropWifiPayload(o, s))));
                                }
                            }
                            else Phase = Phases.AwaitSecret;
                            break;
                        case SharePairingResultKind.Rejected:
                            output.AddRange(End(SuperDropShareOutcome.NotSent(finish.Result.ByMe ? SuperDropShareOutcome.NotSentReason.DeclinedByMe : SuperDropShareOutcome.NotSentReason.DeclinedByThem)));
                            break;
                        case SharePairingResultKind.Failed: output.AddRange(End(SuperDropShareOutcome.NotSent(SuperDropShareOutcome.NotSentReason.PairingFailed))); break;
                        case SharePairingResultKind.TimedOut: output.AddRange(End(SuperDropShareOutcome.NotSent(SuperDropShareOutcome.NotSentReason.TimedOut))); break;
                        case SharePairingResultKind.LineEnded: output.AddRange(End(SuperDropShareOutcome.NotSent(SuperDropShareOutcome.NotSentReason.ChannelBroken))); break;
                    }
                    break;
            }
        }
        return output;
    }

    private IReadOnlyList<SuperDropShareAction> Receive(SuperDropSharePlain message)
    {
        var protocol = SuperDropShareOutcome.NotSent(SuperDropShareOutcome.NotSentReason.ProtocolError);
        switch (Role, Phase, message)
        {
            case (Roles.Joiner, Phases.Idle, SuperDropSharePlain.Offer offered):
                if (SuperDropShareRules.SsidIssue(offered.Value.Ssid) is not null) return End(protocol);
                Offer = offered.Value;
                Phase = Phases.Pairing;
                return [];
            case (_, Phases.Pairing, SuperDropSharePlain.Pair pair):
                if (Role == Roles.Joiner && Offer is null) return End(protocol);
                return Map(_pairing.Receive(pair.Value));
            case (Roles.Joiner, Phases.AwaitSecret, SuperDropSharePlain.Secret secret):
            {
                _received = secret.Payload.Secret;
                if (Offer is null || secret.Payload.Offer != Offer) return End(SuperDropShareOutcome.NotSent(SuperDropShareOutcome.NotSentReason.BadPassword));
                var bad = secret.Payload.Secret.WithBytes(bytes => Offer.Security == SuperDropWifiSecurity.Personal
                    ? SuperDropShareRules.PasswordIssue(bytes) is not null
                    : bytes.Length != 0);
                if (bad) return End(SuperDropShareOutcome.NotSent(SuperDropShareOutcome.NotSentReason.BadPassword));
                Phase = Phases.AwaitJoin;
                return [new SuperDropShareAction.Send(new SuperDropSharePlain.Ack()), new SuperDropShareAction.Join(secret.Payload)];
            }
            case (Roles.Sharer, Phases.AwaitAck, SuperDropSharePlain.Ack):
                _secret?.Wipe();
                Phase = Phases.AwaitJoin;
                return [];
            case (Roles.Sharer, Phases.AwaitAck or Phases.AwaitJoin, SuperDropSharePlain.Joined joined):
                return End(joined.Failure is { } f ? SuperDropShareOutcome.JoinFailed(f) : SuperDropShareOutcome.Joined);
            case (_, _, SuperDropSharePlain.Secret nobodyWaited):
                nobodyWaited.Payload.Secret.Wipe();   // a password nobody was waiting for
                return End(protocol);
            default:
                return End(protocol);
        }
    }

    private IReadOnlyList<SuperDropShareAction> EndedBy(SuperDropShareOutcome.NotSentReason reason)
    {
        switch (Phase)
        {
            case Phases.Idle or Phases.Pairing or Phases.AwaitSecret: return End(SuperDropShareOutcome.NotSent(reason));
            case Phases.AwaitAck or Phases.AwaitJoin:
                return End(Role == Roles.Sharer ? SuperDropShareOutcome.SentUnconfirmed : SuperDropShareOutcome.JoinFailed(SuperDropWifiJoinFailure.Failed));
            default: return [];
        }
    }

    private IReadOnlyList<SuperDropShareAction> End(SuperDropShareOutcome outcome)
    {
        if (Phase == Phases.Finished) return [];
        // a password that was written has left, whatever else went wrong afterwards
        if (PasswordWritten && outcome.Kind == SuperDropShareOutcome.OutcomeKind.NotSent) outcome = SuperDropShareOutcome.SentUnconfirmed;
        Phase = Phases.Finished;
        _secret?.Wipe();
        _received?.Wipe();
        Outcome = outcome;
        return [new SuperDropShareAction.Finish(outcome)];
    }
}
