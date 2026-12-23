using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

// The six digits two people compare (§14.3–§14.6), as the Wi-Fi share (§21.6) needs them. The wire lane owns the pairing of a TLS line; the share only needs
// this much, so it is an interface and a small internal implementation that passes the same vectors (share.json "pairing"). The unifier may drop the
// implementation and hand the share the real one.

/// <summary>A pairing message as it travels inside a sealed frame (§14.3): <c>pair</c> (commit), <c>pairnonce</c>, <c>pairopen</c>, <c>pairmatch</c>.</summary>
public abstract record SharePairMessage
{
    public sealed record Commit(string Hex, bool Alone = false) : SharePairMessage;
    public sealed record Nonce(string Hex) : SharePairMessage;
    public sealed record Open(string Hex) : SharePairMessage;
    public sealed record Match(bool Ok) : SharePairMessage;
}

public enum SharePairingResultKind { Trusted, Rejected, Failed, TimedOut, LineEnded }

/// <summary>What a pairing ended as. <see cref="ByMe"/> is only meaningful for <see cref="SharePairingResultKind.Rejected"/>.</summary>
public readonly record struct SharePairingResult(SharePairingResultKind Kind, bool ByMe = false)
{
    public static readonly SharePairingResult Trusted = new(SharePairingResultKind.Trusted);
    public static readonly SharePairingResult Failed = new(SharePairingResultKind.Failed);
    public static readonly SharePairingResult TimedOut = new(SharePairingResultKind.TimedOut);
    public static readonly SharePairingResult LineEnded = new(SharePairingResultKind.LineEnded);
    public static SharePairingResult Rejected(bool byMe) => new(SharePairingResultKind.Rejected, byMe);
}

public abstract record SharePairingAction
{
    public sealed record Send(SharePairMessage Message) : SharePairingAction;
    /// <summary>The code is known: show it as "482 913".</summary>
    public sealed record ShowCode(string Text) : SharePairingAction;
    public sealed record Finish(SharePairingResult Result) : SharePairingAction;
}

/// <summary>The pairing as the share uses it: messages in, messages and shown things out.</summary>
public interface ISuperDropSharePairing
{
    string? Code { get; }
    SharePairingResult? Result { get; }
    /// <summary>The initiator (the sharer) begins; the responder returns nothing.</summary>
    IReadOnlyList<SharePairingAction> Start();
    IReadOnlyList<SharePairingAction> Receive(SharePairMessage message);
    /// <summary>This side's person pressed "They match" (true) or "They don't match" (false).</summary>
    IReadOnlyList<SharePairingAction> Press(bool ok);
    IReadOnlyList<SharePairingAction> Timeout();
}

/// <summary>The hashes of §14.3 and §14.4 (kept here only for the share; <c>share.json</c> pins them).</summary>
internal static class SharePairCode
{
    private static readonly byte[] CodeDomain = SuperDropRadioBytes.Ascii("superdrop-pair-v1");
    private static readonly byte[] CommitDomain = SuperDropRadioBytes.Ascii("superdrop-pair-commit-v1");
    public const int NonceBytes = 32;

    public static byte[] Commitment(SuperDropId initiator, SuperDropId responder, byte[] nonce) =>
        SHA256.HashData(SuperDropRadioBytes.Join(CommitDomain, initiator.Bytes.ToArray(), responder.Bytes.ToArray(), nonce));

    public static uint Code(SuperDropId initiator, SuperDropId responder, byte[] nonceInitiator, byte[] nonceResponder)
    {
        var digest = SHA256.HashData(SuperDropRadioBytes.Join(CodeDomain, initiator.Bytes.ToArray(), responder.Bytes.ToArray(), nonceInitiator, nonceResponder));
        return (uint)(digest[0] << 24 | digest[1] << 16 | digest[2] << 8 | digest[3]) % 1_000_000;
    }

    public static string Display(uint code)
    {
        var digits = code.ToString("D6");
        return digits[..3] + " " + digits[3..];
    }

    public static byte[] RandomNonce() => RandomNumberGenerator.GetBytes(NonceBytes);
}

/// <summary>The internal pairing: NB7's machine with a commitment first and both nonces (§14.3–§14.6).</summary>
internal sealed class SharePairingMachine : ISuperDropSharePairing
{
    private enum Phase { Idle, AwaitNonce, AwaitOpen, Comparing, Finished }

    private readonly bool _initiator;
    private readonly SuperDropId _me, _peer;
    private readonly byte[] _nonce;
    private Phase _phase = Phase.Idle;
    private byte[]? _peerCommit, _peerNonce;
    private bool? _myPress, _peerPress;

    public string? Code { get; private set; }
    public SharePairingResult? Result { get; private set; }

    public SharePairingMachine(bool initiator, SuperDropId me, SuperDropId peer, byte[]? nonce = null)
    {
        _initiator = initiator;
        _me = me;
        _peer = peer;
        _nonce = nonce ?? SharePairCode.RandomNonce();
    }

    private SuperDropId InitiatorId => _initiator ? _me : _peer;
    private SuperDropId ResponderId => _initiator ? _peer : _me;

    public IReadOnlyList<SharePairingAction> Start()
    {
        if (!_initiator || _phase != Phase.Idle) return [];
        _phase = Phase.AwaitNonce;
        return [new SharePairingAction.Send(new SharePairMessage.Commit(SuperDropRadioBytes.Hex(SharePairCode.Commitment(_me, _peer, _nonce))))];
    }

    public IReadOnlyList<SharePairingAction> Timeout() => _phase == Phase.Finished ? [] : End(SharePairingResult.TimedOut);

    public IReadOnlyList<SharePairingAction> Press(bool ok)
    {
        if (_phase != Phase.Comparing || _myPress is not null) return [];
        _myPress = ok;
        var actions = new List<SharePairingAction> { new SharePairingAction.Send(new SharePairMessage.Match(ok)) };
        if (!ok) { actions.AddRange(End(SharePairingResult.Rejected(true))); return actions; }
        if (_peerPress == true) actions.AddRange(End(SharePairingResult.Trusted));
        return actions;
    }

    public IReadOnlyList<SharePairingAction> Receive(SharePairMessage message)
    {
        if (_phase == Phase.Finished) return [];
        switch (message, _initiator, _phase)
        {
            case (SharePairMessage.Commit c, false, Phase.Idle):
                if (!SuperDropRadioBytes.IsLowerHex(c.Hex, 64)) return End(SharePairingResult.Failed);
                _peerCommit = SuperDropRadioBytes.FromHex(c.Hex);
                _phase = Phase.AwaitOpen;
                return [new SharePairingAction.Send(new SharePairMessage.Nonce(SuperDropRadioBytes.Hex(_nonce)))];
            case (SharePairMessage.Nonce n, true, Phase.AwaitNonce):
            {
                // a nonce that is this side's own, handed back, is a reflection and no answer
                if (!SuperDropRadioBytes.IsLowerHex(n.Hex, 64) || SuperDropRadioBytes.FromHex(n.Hex) is not { } bytes || bytes.AsSpan().SequenceEqual(_nonce)) return End(SharePairingResult.Failed);
                _peerNonce = bytes;
                _phase = Phase.Comparing;
                return [new SharePairingAction.Send(new SharePairMessage.Open(SuperDropRadioBytes.Hex(_nonce))), new SharePairingAction.ShowCode(ComputeCode())];
            }
            case (SharePairMessage.Open o, false, Phase.AwaitOpen):
            {
                // a commitment that does not open closes the line (§14.3)
                if (!SuperDropRadioBytes.IsLowerHex(o.Hex, 64) || SuperDropRadioBytes.FromHex(o.Hex) is not { } bytes || _peerCommit is null
                    || !CryptographicOperations.FixedTimeEquals(SharePairCode.Commitment(_peer, _me, bytes), _peerCommit)) return End(SharePairingResult.Failed);
                _peerNonce = bytes;
                _phase = Phase.Comparing;
                return [new SharePairingAction.ShowCode(ComputeCode())];
            }
            case (SharePairMessage.Match m, _, Phase.Comparing):
                if (_peerPress is not null) return End(SharePairingResult.Failed);   // one answer from the other side, ever
                _peerPress = m.Ok;
                if (!m.Ok) return End(SharePairingResult.Rejected(false));
                return _myPress == true ? End(SharePairingResult.Trusted) : [];
            default:
                return End(SharePairingResult.Failed);   // a repeat, a message from the wrong side or out of turn
        }
    }

    private string ComputeCode()
    {
        var nonceI = _initiator ? _nonce : _peerNonce ?? [];
        var nonceR = _initiator ? _peerNonce ?? [] : _nonce;
        return Code = SharePairCode.Display(SharePairCode.Code(InitiatorId, ResponderId, nonceI, nonceR));
    }

    private IReadOnlyList<SharePairingAction> End(SharePairingResult result)
    {
        _phase = Phase.Finished;
        Result = result;
        return [new SharePairingAction.Finish(result)];
    }

    /// <summary>For the vectors: the commitment and the code this machine would show for given inputs.</summary>
    internal static (byte[] Commitment, string Display) Vector(SuperDropId initiator, SuperDropId responder, byte[] nonceI, byte[] nonceR) =>
        (SharePairCode.Commitment(initiator, responder, nonceI), SharePairCode.Display(SharePairCode.Code(initiator, responder, nonceI, nonceR)));
}

/// <summary>How a pairing message is written inside a sealed frame (§14.3).</summary>
public static class SharePairJson
{
    public static string Encode(SharePairMessage message) => message switch
    {
        SharePairMessage.Commit c => $"{{\"t\":\"pair\",\"commit\":\"{c.Hex}\"" + (c.Alone ? ",\"alone\":true" : "") + "}",
        SharePairMessage.Nonce n => $"{{\"t\":\"pairnonce\",\"n\":\"{n.Hex}\"}}",
        SharePairMessage.Open o => $"{{\"t\":\"pairopen\",\"n\":\"{o.Hex}\"}}",
        SharePairMessage.Match m => $"{{\"t\":\"pairmatch\",\"ok\":{(m.Ok ? "true" : "false")}}}",
        _ => throw new ArgumentOutOfRangeException(nameof(message)),
    };

    /// <summary>Null for anything that is not exactly a pairing message.</summary>
    public static SharePairMessage? Decode(JsonElement o)
    {
        if (o.ValueKind != JsonValueKind.Object || !o.TryGetProperty("t", out var t) || t.ValueKind != JsonValueKind.String) return null;
        switch (t.GetString())
        {
            case "pair":
            {
                if (!o.TryGetProperty("commit", out var c) || c.ValueKind != JsonValueKind.String || !SuperDropRadioBytes.IsLowerHex(c.GetString(), 64)) return null;
                var alone = false;
                if (o.TryGetProperty("alone", out var a)) { if (a.ValueKind is not (JsonValueKind.True or JsonValueKind.False)) return null; alone = a.GetBoolean(); }
                return new SharePairMessage.Commit(c.GetString()!, alone);
            }
            case "pairnonce" or "pairopen":
            {
                if (!o.TryGetProperty("n", out var n) || n.ValueKind != JsonValueKind.String || !SuperDropRadioBytes.IsLowerHex(n.GetString(), 64)) return null;
                return t.GetString() == "pairnonce" ? new SharePairMessage.Nonce(n.GetString()!) : new SharePairMessage.Open(n.GetString()!);
            }
            case "pairmatch":
                return o.TryGetProperty("ok", out var ok) && ok.ValueKind is JsonValueKind.True or JsonValueKind.False ? new SharePairMessage.Match(ok.GetBoolean()) : null;
            default:
                return null;
        }
    }

    public static byte[] Bytes(SharePairMessage message) => Encoding.UTF8.GetBytes(Encode(message));
}
