using System.Security.Cryptography;
using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>The code two people compare, and the commitment that makes it worth comparing (§14.3, §14.4).</summary>
public static class SuperDropPairCode
{
    public const int NonceBytes = 32;
    /// <summary>How long a pairing may take from the first message (§14.6).</summary>
    public const int TimeoutSeconds = 120;
    private static readonly byte[] CodeDomain = Encoding.ASCII.GetBytes("superdrop-pair-v1");
    private static readonly byte[] CommitDomain = Encoding.ASCII.GetBytes("superdrop-pair-commit-v1");

    private static byte[] Join(params ReadOnlyMemory<byte>[] parts)
    {
        var all = new byte[parts.Sum(p => p.Length)];
        var at = 0;
        foreach (var p in parts) { p.Span.CopyTo(all.AsSpan(at)); at += p.Length; }
        return all;
    }

    /// <summary>SHA-256("superdrop-pair-commit-v1" ‖ ID_I ‖ ID_R ‖ nonce_I).</summary>
    public static byte[] Commitment(SuperDropId initiator, SuperDropId responder, ReadOnlySpan<byte> nonce) =>
        SHA256.HashData(Join(CommitDomain, initiator.Bytes.ToArray(), responder.Bytes.ToArray(), nonce.ToArray()));

    /// <summary>The six digits: the first four bytes of SHA-256("superdrop-pair-v1" ‖ ID_I ‖ ID_R ‖ nonce_I ‖ nonce_R), big-endian, modulo 10^6.</summary>
    public static uint Code(SuperDropId initiator, SuperDropId responder, ReadOnlySpan<byte> nonceInitiator, ReadOnlySpan<byte> nonceResponder)
    {
        var digest = SHA256.HashData(Join(CodeDomain, initiator.Bytes.ToArray(), responder.Bytes.ToArray(), nonceInitiator.ToArray(), nonceResponder.ToArray()));
        var value = (uint)digest[0] << 24 | (uint)digest[1] << 16 | (uint)digest[2] << 8 | digest[3];
        return value % 1_000_000;
    }

    /// <summary>"482 913": six digits, zero-padded, a space between the two groups of three.</summary>
    public static string Display(uint code)
    {
        var digits = code.ToString("D6", System.Globalization.CultureInfo.InvariantCulture);
        return digits[..3] + " " + digits[3..];
    }

    public static byte[] RandomNonce(ISuperDropRandom? random = null)
    {
        var nonce = new byte[NonceBytes];
        (random ?? SuperDropSystemRandom.Instance).Fill(nonce);
        return nonce;
    }

    /// <summary>Two computers' commitments or nonces compared without telling where they differ.</summary>
    internal static bool SameBytes(ReadOnlySpan<byte> a, ReadOnlySpan<byte> b) => CryptographicOperations.FixedTimeEquals(a, b);
}

public enum SuperDropPairingResultKind
{
    /// <summary>Both people pressed "They match" (§14.5).</summary>
    Trusted,
    /// <summary>Somebody pressed "They don't match". Nothing is stored.</summary>
    Rejected,
    /// <summary>The other side broke the rules (a bad opening, a message out of turn, a repeat): the line is closed, nothing is stored.</summary>
    Failed,
    /// <summary>Two minutes passed with no result.</summary>
    TimedOut,
    /// <summary>The line closed before a result.</summary>
    LineEnded,
}

/// <summary>What a pairing ended as; <see cref="ByMe"/> says whose person pressed "They don't match".</summary>
public readonly record struct SuperDropPairingResult(SuperDropPairingResultKind Kind, bool ByMe = false)
{
    public static readonly SuperDropPairingResult Trusted = new(SuperDropPairingResultKind.Trusted);
    public static readonly SuperDropPairingResult Failed = new(SuperDropPairingResultKind.Failed);
    public static readonly SuperDropPairingResult TimedOut = new(SuperDropPairingResultKind.TimedOut);
    public static readonly SuperDropPairingResult LineEnded = new(SuperDropPairingResultKind.LineEnded);
    public static SuperDropPairingResult Rejected(bool byMe) => new(SuperDropPairingResultKind.Rejected, byMe);
}

public enum SuperDropPairingRole { Initiator, Responder }

public enum SuperDropPairingPhase { Idle, AwaitNonce, AwaitOpen, Comparing, Finished }

/// <summary>An event of a pairing: the initiator begins, a message arrives, a person presses a button, two minutes pass.</summary>
public abstract record SuperDropPairingEvent
{
    public sealed record Start(bool Alone) : SuperDropPairingEvent;
    public sealed record Received(SuperDropMessage Message) : SuperDropPairingEvent;
    public sealed record Press(bool Ok) : SuperDropPairingEvent;
    public sealed record Timeout : SuperDropPairingEvent;
}

/// <summary>What a pairing asks its line to do.</summary>
public abstract record SuperDropPairingAction
{
    public sealed record Send(SuperDropMessage Message) : SuperDropPairingAction;
    /// <summary>The code is known: show it (already grouped as <see cref="SuperDropPairCode.Display"/>).</summary>
    public sealed record ShowCode(string Code) : SuperDropPairingAction;
    public sealed record Finish(SuperDropPairingResult Result) : SuperDropPairingAction;
}

/// <summary>
/// One pairing, as a pure machine (§14.3-§14.6): the messages in, the messages and shown things out. The initiator is the side that opened the line.
/// Commitments and nonces are compared in constant time. The clock is an event (<see cref="SuperDropPairingEvent.Timeout"/> after two minutes).
/// </summary>
public sealed class SuperDropPairingMachine(SuperDropPairingRole role, SuperDropId me, SuperDropId peer, byte[] nonce)
{
    private byte[]? _peerCommit, _peerNonce;

    public SuperDropPairingRole Role { get; } = role;
    public SuperDropPairingPhase Phase { get; private set; } = SuperDropPairingPhase.Idle;
    public string? Code { get; private set; }
    public bool Alone { get; private set; }
    public SuperDropPairingResult? Result { get; private set; }
    public bool? MyPress { get; private set; }
    public bool? PeerPress { get; private set; }

    private SuperDropId Initiator => Role == SuperDropPairingRole.Initiator ? me : peer;
    private SuperDropId Responder => Role == SuperDropPairingRole.Initiator ? peer : me;

    public IReadOnlyList<SuperDropPairingAction> Handle(SuperDropPairingEvent e)
    {
        if (Phase == SuperDropPairingPhase.Finished) return [];
        switch (e)
        {
            case SuperDropPairingEvent.Start start:
            {
                if (Role != SuperDropPairingRole.Initiator || Phase != SuperDropPairingPhase.Idle) return [];
                Alone = start.Alone;
                Phase = SuperDropPairingPhase.AwaitNonce;
                var commit = Convert.ToHexStringLower(SuperDropPairCode.Commitment(me, peer, nonce));
                return [new SuperDropPairingAction.Send(new SuperDropMessage.Pair(commit, start.Alone))];
            }
            case SuperDropPairingEvent.Timeout: return End(SuperDropPairingResult.TimedOut);
            case SuperDropPairingEvent.Press press:
            {
                if (Phase != SuperDropPairingPhase.Comparing || MyPress is not null) return [];
                MyPress = press.Ok;
                var actions = new List<SuperDropPairingAction> { new SuperDropPairingAction.Send(new SuperDropMessage.PairMatch(press.Ok)) };
                if (!press.Ok) { actions.AddRange(End(SuperDropPairingResult.Rejected(true))); return actions; }
                if (PeerPress == true) actions.AddRange(End(SuperDropPairingResult.Trusted));
                return actions;
            }
            case SuperDropPairingEvent.Received received: return Receive(received.Message);
            default: return [];
        }
    }

    private IReadOnlyList<SuperDropPairingAction> Receive(SuperDropMessage message)
    {
        switch (message, Role, Phase)
        {
            case (SuperDropMessage.Pair pair, SuperDropPairingRole.Responder, SuperDropPairingPhase.Idle):
            {
                if (!TryHex(pair.Commit, 32, out var commit)) return End(SuperDropPairingResult.Failed);
                _peerCommit = commit;
                Alone = pair.Alone;
                Phase = SuperDropPairingPhase.AwaitOpen;
                return [new SuperDropPairingAction.Send(new SuperDropMessage.PairNonce(Convert.ToHexStringLower(nonce)))];
            }
            case (SuperDropMessage.PairNonce n, SuperDropPairingRole.Initiator, SuperDropPairingPhase.AwaitNonce):
            {
                // a nonce that is this side's own, handed back, is a reflection and no answer
                if (!TryHex(n.Nonce, SuperDropPairCode.NonceBytes, out var bytes) || SuperDropPairCode.SameBytes(bytes, nonce)) return End(SuperDropPairingResult.Failed);
                _peerNonce = bytes;
                Phase = SuperDropPairingPhase.Comparing;
                return [new SuperDropPairingAction.Send(new SuperDropMessage.PairOpen(Convert.ToHexStringLower(nonce))), new SuperDropPairingAction.ShowCode(ComputeCode())];
            }
            case (SuperDropMessage.PairOpen o, SuperDropPairingRole.Responder, SuperDropPairingPhase.AwaitOpen):
            {
                // a commitment that does not open closes the line (§14.3)
                if (!TryHex(o.Nonce, SuperDropPairCode.NonceBytes, out var bytes) || _peerCommit is null
                    || !SuperDropPairCode.SameBytes(SuperDropPairCode.Commitment(peer, me, bytes), _peerCommit)) return End(SuperDropPairingResult.Failed);
                _peerNonce = bytes;
                Phase = SuperDropPairingPhase.Comparing;
                return [new SuperDropPairingAction.ShowCode(ComputeCode())];
            }
            case (SuperDropMessage.PairMatch m, _, SuperDropPairingPhase.Comparing):
                if (PeerPress is not null) return End(SuperDropPairingResult.Failed); // one answer from the other side, ever
                PeerPress = m.Ok;
                if (!m.Ok) return End(SuperDropPairingResult.Rejected(false));
                return MyPress == true ? End(SuperDropPairingResult.Trusted) : [];
            default:
                return End(SuperDropPairingResult.Failed); // a repeat, a message from the wrong side or out of turn
        }
    }

    private static bool TryHex(string text, int length, out byte[] bytes)
    {
        bytes = [];
        if (!SuperDropHex.IsLower(text, length * 2)) return false;
        bytes = Convert.FromHexString(text);
        return true;
    }

    private string ComputeCode()
    {
        var nonceI = Role == SuperDropPairingRole.Initiator ? nonce : _peerNonce ?? [];
        var nonceR = Role == SuperDropPairingRole.Initiator ? _peerNonce ?? [] : nonce;
        Code = SuperDropPairCode.Display(SuperDropPairCode.Code(Initiator, Responder, nonceI, nonceR));
        return Code;
    }

    private IReadOnlyList<SuperDropPairingAction> End(SuperDropPairingResult result)
    {
        Phase = SuperDropPairingPhase.Finished;
        Result = result;
        return [new SuperDropPairingAction.Finish(result)];
    }
}
