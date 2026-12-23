using System.Security.Cryptography;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// Why a channel ended. <b>No case carries text from the other side and none can carry a password</b>: these are printed, logged and shown in test state.
/// </summary>
public enum SuperDropShareError
{
    /// <summary>A frame whose length or type is wrong.</summary>
    BadFrame,
    /// <summary>A frame longer than <see cref="SuperDropShareFrame.MaxBody"/>.</summary>
    FrameTooLarge,
    BadVersion,
    /// <summary>A public key that is not a P-256 point.</summary>
    BadKey,
    BadSignature,
    /// <summary>The other side's key is not the computer this side expected (initiator): the channel ends at once.</summary>
    WrongComputer,
    /// <summary>The other side is not a trusted computer (responder).</summary>
    NotTrusted,
    /// <summary>A frame of a type that does not belong at this point of the conversation.</summary>
    OutOfTurn,
    /// <summary>A sealed frame that does not open: tampered, replayed, reordered, dropped, or from the wrong direction.</summary>
    DecryptFailed,
    Exhausted,
    Closed,
    /// <summary>A plaintext message that is not one of the messages of §21.4.</summary>
    BadMessage,
}

/// <summary>The one exception of the share channel. Its message is the reason's name and nothing else.</summary>
public sealed class SuperDropShareException(SuperDropShareError error) : Exception(error.ToString())
{
    public SuperDropShareError Error { get; } = error;
}

public static class SuperDropShareDomain
{
    public static readonly byte[] InitiatorSigned = SuperDropRadioBytes.Ascii("superdrop-share-v1 init");
    public static readonly byte[] ResponderSigned = SuperDropRadioBytes.Ascii("superdrop-share-v1 resp");
    public static readonly byte[] Transcript = SuperDropRadioBytes.Ascii("superdrop-share-v1 transcript");
    public static readonly byte[] ToResponder = SuperDropRadioBytes.Ascii("superdrop-share-v1 i2r");
    public static readonly byte[] ToInitiator = SuperDropRadioBytes.Ascii("superdrop-share-v1 r2i");
}

/// <summary>The frame of the channel (§21.2): <c>length (4, big-endian, = 1 + body) ‖ type (1) ‖ body</c>.</summary>
public static class SuperDropShareFrame
{
    public const byte TypeInit = 1;
    public const byte TypeResponse = 2;
    public const byte TypeSealed = 3;
    /// <summary>The most a body may hold. A password message is under 200 bytes; everything is far below this.</summary>
    public const int MaxBody = 16 * 1024;
    /// <summary>The most bytes a channel keeps before its handshake is done: one handshake frame (200 bytes) with a little room.</summary>
    public const int PreHandshakeLimit = 256;

    public static byte[] Encode(byte type, ReadOnlySpan<byte> body)
    {
        var out_ = new byte[5 + body.Length];
        SuperDropRadioBytes.U32((uint)(1 + body.Length)).CopyTo(out_, 0);
        out_[4] = type;
        body.CopyTo(out_.AsSpan(5));
        return out_;
    }
}

/// <summary>Reads frames out of a stream of bytes of any chunking (a Bluetooth write is 20 to 512 bytes).</summary>
public sealed class SuperDropShareFrameReader
{
    public readonly record struct Frame(byte Type, byte[] Body);

    private readonly List<byte> _buffer = [];
    public void Append(ReadOnlySpan<byte> bytes) => _buffer.AddRange(bytes.ToArray());
    public int Buffered => _buffer.Count;

    /// <summary>The next whole frame, null when more bytes are needed. A bad length or type throws: the channel ends (§21.2).</summary>
    public Frame? Next()
    {
        if (_buffer.Count < 4) return null;
        var length = _buffer[0] << 24 | _buffer[1] << 16 | _buffer[2] << 8 | _buffer[3];
        if (length < 1) throw new SuperDropShareException(SuperDropShareError.BadFrame);
        if (length - 1 > SuperDropShareFrame.MaxBody) throw new SuperDropShareException(SuperDropShareError.FrameTooLarge);
        if (_buffer.Count < 4 + length) return null;
        var type = _buffer[4];
        if (type is not (SuperDropShareFrame.TypeInit or SuperDropShareFrame.TypeResponse or SuperDropShareFrame.TypeSealed))
            throw new SuperDropShareException(SuperDropShareError.BadFrame);
        var body = _buffer.GetRange(5, length - 1).ToArray();
        _buffer.RemoveRange(0, 4 + length);
        return new Frame(type, body);
    }
}

/// <summary>The two keys of one channel (§21.3).</summary>
public sealed record SuperDropShareKeys(byte[] ToResponder, byte[] ToInitiator, byte[] TranscriptHash);

/// <summary>
/// The handshake (§21.3): each side sends a fresh P-256 key signed by its identity key; the keys agree on a secret; the secret and the whole
/// transcript make two AES-256 keys.
/// </summary>
public static class SuperDropShareHandshake
{
    public const byte Version = 1;
    public const int KeyLength = 65;
    public const int SignatureLength = 64;
    public const int BodyLength = 1 + KeyLength + KeyLength + SignatureLength;

    public sealed record Body(byte[] Ephemeral, byte[] Identity, byte[] Signature);

    internal static byte[] InitiatorSigned(SuperDropId responder, byte[] ephemeral) =>
        SuperDropRadioBytes.Join(SuperDropShareDomain.InitiatorSigned, responder.Bytes.ToArray(), ephemeral);

    internal static byte[] ResponderSigned(SuperDropId initiator, byte[] initiatorEphemeral, byte[] ephemeral) =>
        SuperDropRadioBytes.Join(SuperDropShareDomain.ResponderSigned, initiator.Bytes.ToArray(), initiatorEphemeral, ephemeral);

    public static Body Parse(byte[] body)
    {
        if (body.Length != BodyLength) throw new SuperDropShareException(SuperDropShareError.BadFrame);
        if (body[0] != Version) throw new SuperDropShareException(SuperDropShareError.BadVersion);
        return new Body(body[1..(1 + KeyLength)], body[(1 + KeyLength)..(1 + 2 * KeyLength)], body[(1 + 2 * KeyLength)..]);
    }

    internal static byte[] Assemble(byte[] ephemeral, byte[] identity, byte[] signature) => SuperDropRadioBytes.Join([Version], ephemeral, identity, signature);

    /// <summary>The two keys: HKDF-SHA256 over the ECDH secret, salted with the transcript hash (§21.3).</summary>
    public static SuperDropShareKeys DeriveKeys(byte[] sharedSecret, byte[] initiatorBody, byte[] responderBody)
    {
        var transcript = SHA256.HashData(SuperDropRadioBytes.Join(SuperDropShareDomain.Transcript, initiatorBody, responderBody));
        byte[] Key(byte[] info) => HKDF.DeriveKey(HashAlgorithmName.SHA256, sharedSecret, 32, transcript, info);
        return new SuperDropShareKeys(Key(SuperDropShareDomain.ToResponder), Key(SuperDropShareDomain.ToInitiator), transcript);
    }

    /// <summary>The ID a public key hashes to; throws <see cref="SuperDropShareError.BadKey"/> for something that is not a P-256 point.</summary>
    internal static SuperDropId IdOf(byte[] publicKey) => SuperDropId.FromPublicKey(publicKey) ?? throw new SuperDropShareException(SuperDropShareError.BadKey);

    internal static void Verify(byte[] signature, byte[] data, byte[] publicKey)
    {
        if (!SuperDropEcKey.Verify(publicKey, data, signature)) throw new SuperDropShareException(SuperDropShareError.BadSignature);
    }

    internal static byte[] Agree(ISuperDropEcdhKey mine, byte[] theirs)
    {
        try { return mine.Agree(theirs); }
        catch (CryptographicException) { throw new SuperDropShareException(SuperDropShareError.BadKey); }
    }
}

/// <summary>The sharer's half (the side that opened the channel).</summary>
public sealed class SuperDropShareInitiator
{
    private readonly ISuperDropIdentityKey _identity;
    private readonly ISuperDropEcdhKey _ephemeral;
    private byte[]? _sentBody;
    public SuperDropId Me { get; }
    public SuperDropId Expected { get; }

    public SuperDropShareInitiator(ISuperDropIdentityKey identity, SuperDropId expected, ISuperDropEcdhKey? ephemeral = null)
    {
        _identity = identity;
        _ephemeral = ephemeral ?? SuperDropEcKey.Generate();
        Expected = expected;
        Me = SuperDropShareHandshake.IdOf(identity.PublicKey);
    }

    public byte[] MakeBody()
    {
        var epk = _ephemeral.PublicKey;
        var signature = _identity.Sign(SuperDropShareHandshake.InitiatorSigned(Expected, epk));
        return _sentBody = SuperDropShareHandshake.Assemble(epk, _identity.PublicKey, signature);
    }

    /// <summary>The responder's answer: its key must hash to the ID this side expected, its ephemeral key must be signed by it (§21.3).</summary>
    public SuperDropShareKeys Finish(byte[] responderBody)
    {
        if (_sentBody is null) throw new SuperDropShareException(SuperDropShareError.OutOfTurn);
        var parsed = SuperDropShareHandshake.Parse(responderBody);
        var id = SuperDropShareHandshake.IdOf(parsed.Identity);
        if (id != Expected) throw new SuperDropShareException(SuperDropShareError.WrongComputer);
        SuperDropShareHandshake.Verify(parsed.Signature, SuperDropShareHandshake.ResponderSigned(Me, _ephemeral.PublicKey, parsed.Ephemeral), parsed.Identity);
        var secret = SuperDropShareHandshake.Agree(_ephemeral, parsed.Ephemeral);
        return SuperDropShareHandshake.DeriveKeys(secret, _sentBody, responderBody);
    }
}

/// <summary>The joiner's half (the side that was reached).</summary>
public sealed class SuperDropShareResponder
{
    private readonly ISuperDropIdentityKey _identity;
    private readonly ISuperDropEcdhKey _ephemeral;
    private readonly Func<SuperDropId, bool> _isAllowed;
    public SuperDropId Me { get; }

    /// <param name="isAllowed">Is this a computer the person trusts? Asked with the ID the initiator's key hashes to, before anything is answered.</param>
    public SuperDropShareResponder(ISuperDropIdentityKey identity, Func<SuperDropId, bool> isAllowed, ISuperDropEcdhKey? ephemeral = null)
    {
        _identity = identity;
        _ephemeral = ephemeral ?? SuperDropEcKey.Generate();
        _isAllowed = isAllowed;
        Me = SuperDropShareHandshake.IdOf(identity.PublicKey);
    }

    public (byte[] Body, SuperDropShareKeys Keys, SuperDropId Initiator) Accept(byte[] initiatorBody)
    {
        var parsed = SuperDropShareHandshake.Parse(initiatorBody);
        var id = SuperDropShareHandshake.IdOf(parsed.Identity);
        if (!_isAllowed(id)) throw new SuperDropShareException(SuperDropShareError.NotTrusted);
        SuperDropShareHandshake.Verify(parsed.Signature, SuperDropShareHandshake.InitiatorSigned(Me, parsed.Ephemeral), parsed.Identity);
        var secret = SuperDropShareHandshake.Agree(_ephemeral, parsed.Ephemeral);
        var mine = _ephemeral.PublicKey;
        var signature = _identity.Sign(SuperDropShareHandshake.ResponderSigned(id, parsed.Ephemeral, mine));
        var body = SuperDropShareHandshake.Assemble(mine, _identity.PublicKey, signature);
        return (body, SuperDropShareHandshake.DeriveKeys(secret, initiatorBody, body), id);
    }
}

/// <summary>
/// Seals and opens the frames of one channel after the handshake (§21.4): AES-256-GCM, a key per direction, an implicit counter per direction
/// (so a replayed, reordered or dropped frame does not open), the direction and counter in the authenticated data.
/// </summary>
public sealed class SuperDropShareSealer
{
    public enum Side { Initiator, Responder }

    private readonly byte[] _sendKey;
    private readonly byte[] _receiveKey;
    private readonly byte _sendDirection;
    private readonly byte _receiveDirection;
    public ulong SendCounter { get; private set; }
    public ulong ReceiveCounter { get; private set; }

    public SuperDropShareSealer(Side side, SuperDropShareKeys keys, ulong sendCounter = 0, ulong receiveCounter = 0)
    {
        if (side == Side.Initiator) { _sendKey = keys.ToResponder; _receiveKey = keys.ToInitiator; _sendDirection = 1; _receiveDirection = 2; }
        else { _sendKey = keys.ToInitiator; _receiveKey = keys.ToResponder; _sendDirection = 2; _receiveDirection = 1; }
        SendCounter = sendCounter;
        ReceiveCounter = receiveCounter;
    }

    private static byte[] Nonce(ulong counter) => SuperDropRadioBytes.Join([0, 0, 0, 0], SuperDropRadioBytes.U64(counter));
    private static byte[] Aad(byte direction, ulong counter) => SuperDropRadioBytes.Join([SuperDropShareFrame.TypeSealed, direction], SuperDropRadioBytes.U64(counter));

    /// <summary>The body of a sealed frame: ciphertext ‖ 16-byte tag.</summary>
    public byte[] Seal(ReadOnlySpan<byte> plaintext)
    {
        if (plaintext.Length + 16 > SuperDropShareFrame.MaxBody) throw new SuperDropShareException(SuperDropShareError.FrameTooLarge);
        if (SendCounter == ulong.MaxValue) throw new SuperDropShareException(SuperDropShareError.Exhausted);
        var body = new byte[plaintext.Length + 16];
        using (var aes = new AesGcm(_sendKey, 16))
            aes.Encrypt(Nonce(SendCounter), plaintext, body.AsSpan(0, plaintext.Length), body.AsSpan(plaintext.Length, 16), Aad(_sendDirection, SendCounter));
        SendCounter++;
        return body;
    }

    /// <summary>The plaintext of a sealed frame's body. Any failure ends the channel (the counter is not advanced by a failure, but the caller closes).</summary>
    public byte[] Open(ReadOnlySpan<byte> body)
    {
        if (body.Length < 16 || ReceiveCounter == ulong.MaxValue) throw new SuperDropShareException(SuperDropShareError.DecryptFailed);
        var plain = new byte[body.Length - 16];
        try
        {
            using var aes = new AesGcm(_receiveKey, 16);
            aes.Decrypt(Nonce(ReceiveCounter), body[..^16], body[^16..], plain, Aad(_receiveDirection, ReceiveCounter));
        }
        catch (CryptographicException) { throw new SuperDropShareException(SuperDropShareError.DecryptFailed); }
        ReceiveCounter++;
        return plain;
    }
}

/// <summary>One whole channel as a synchronous object: bytes in, frames to write and plain messages out. No I/O, no clock.</summary>
public sealed class SuperDropShareChannel
{
    public enum ChannelRole { Initiator, Responder }

    public sealed class Output
    {
        /// <summary>Frames to write, in order.</summary>
        public List<byte[]> Frames { get; } = [];
        /// <summary>Plaintext messages that arrived, in order.</summary>
        public List<byte[]> Plain { get; } = [];
        /// <summary>Set once, when the handshake just finished: the other computer's ID.</summary>
        public SuperDropId? Established { get; set; }
    }

    public ChannelRole Role { get; }
    private SuperDropShareInitiator? _initiator;
    private SuperDropShareResponder? _responder;
    private readonly SuperDropShareFrameReader _reader = new();
    private SuperDropShareSealer? _sealer;
    public SuperDropId? Peer { get; private set; }
    public SuperDropShareError? Failure { get; private set; }

    public SuperDropShareChannel(ISuperDropIdentityKey initiating, SuperDropId expecting, ISuperDropEcdhKey? ephemeral = null)
    {
        Role = ChannelRole.Initiator;
        _initiator = new SuperDropShareInitiator(initiating, expecting, ephemeral);
    }

    public SuperDropShareChannel(ISuperDropIdentityKey responding, Func<SuperDropId, bool> isAllowed, ISuperDropEcdhKey? ephemeral = null)
    {
        Role = ChannelRole.Responder;
        _responder = new SuperDropShareResponder(responding, isAllowed, ephemeral);
    }

    public bool IsEstablished => _sealer is not null && Failure is null;

    private SuperDropShareException Fail(SuperDropShareError error)
    {
        Failure ??= error;
        _sealer = null;
        _initiator = null;
        _responder = null;
        return new SuperDropShareException(error);
    }

    /// <summary>The frames to write first: the initiator's hello, nothing for the responder.</summary>
    public IReadOnlyList<byte[]> Start()
    {
        if (Failure is { } failure) throw new SuperDropShareException(failure);
        if (_initiator is null) return [];
        try { return [SuperDropShareFrame.Encode(SuperDropShareFrame.TypeInit, _initiator.MakeBody())]; }
        catch (SuperDropShareException e) { throw Fail(e.Error); }
        catch (CryptographicException) { throw Fail(SuperDropShareError.BadKey); }
    }

    /// <summary>Bytes from the radio. Throws when the channel must end (the channel is then closed for good).</summary>
    public Output Receive(ReadOnlySpan<byte> bytes)
    {
        if (Failure is { } failure) throw new SuperDropShareException(failure);
        // Bounded before anything is parsed (§21.2): until the handshake is done at most one handshake frame is ever kept (a computer nobody has
        // proved yet gets no more room than that), and afterwards never more than two whole frames.
        var limit = _sealer is null ? SuperDropShareFrame.PreHandshakeLimit : 2 * (SuperDropShareFrame.MaxBody + 5);
        if (_reader.Buffered + bytes.Length > limit) throw Fail(SuperDropShareError.FrameTooLarge);
        _reader.Append(bytes);
        var output = new Output();
        try
        {
            while (_reader.Next() is { } frame)
            {
                switch (frame.Type, _sealer is null)
                {
                    case (SuperDropShareFrame.TypeInit, true):
                    {
                        if (_responder is null) throw new SuperDropShareException(SuperDropShareError.OutOfTurn);
                        var result = _responder.Accept(frame.Body);
                        _sealer = new SuperDropShareSealer(SuperDropShareSealer.Side.Responder, result.Keys);
                        Peer = result.Initiator;
                        _responder = null;
                        output.Frames.Add(SuperDropShareFrame.Encode(SuperDropShareFrame.TypeResponse, result.Body));
                        output.Established = result.Initiator;
                        break;
                    }
                    case (SuperDropShareFrame.TypeResponse, true):
                    {
                        if (_initiator is null) throw new SuperDropShareException(SuperDropShareError.OutOfTurn);
                        var keys = _initiator.Finish(frame.Body);
                        _sealer = new SuperDropShareSealer(SuperDropShareSealer.Side.Initiator, keys);
                        Peer = _initiator.Expected;
                        _initiator = null;
                        output.Established = Peer;
                        break;
                    }
                    case (SuperDropShareFrame.TypeSealed, false):
                        output.Plain.Add(_sealer!.Open(frame.Body));
                        break;
                    default:
                        throw new SuperDropShareException(SuperDropShareError.OutOfTurn);
                }
            }
        }
        catch (SuperDropShareException e) { throw Fail(e.Error); }
        catch (CryptographicException) { throw Fail(SuperDropShareError.BadKey); }
        return output;
    }

    /// <summary>A plaintext message, sealed and framed, ready to write.</summary>
    public byte[] Send(ReadOnlySpan<byte> plaintext)
    {
        if (Failure is { } failure) throw new SuperDropShareException(failure);
        if (_sealer is null) throw new SuperDropShareException(SuperDropShareError.OutOfTurn);
        try { return SuperDropShareFrame.Encode(SuperDropShareFrame.TypeSealed, _sealer.Seal(plaintext)); }
        catch (SuperDropShareException e) { throw Fail(e.Error); }
    }
}
