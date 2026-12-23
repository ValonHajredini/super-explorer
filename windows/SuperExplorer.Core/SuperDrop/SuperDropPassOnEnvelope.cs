using System.Security.Cryptography;
using System.Text;

namespace SuperExplorer.Core.SuperDrop;

// NB16 (rule book §23): a question and its answer, passed on from computer to computer over short Bluetooth connections, each sealed so that only the one
// computer it is meant for can read it. Pure; a radio carries the bytes, everything about them is decided here.

/// <summary>Why an envelope was refused. <b>No case carries text from the envelope</b>: these are counted, logged and shown in test state.</summary>
public enum SuperDropPassOnError { BadVersion, BadType, TooLarge, Malformed, BadKey, BadSignature, DecryptFailed, NotForMe, Expired, FromTheFuture, Replay, WrongSender }

/// <summary>A value or the reason there is none.</summary>
public readonly record struct SuperDropPassOnResult<T>(T? Value, SuperDropPassOnError? Error)
{
    public bool IsSuccess => Error is null;
    public static implicit operator SuperDropPassOnResult<T>(T value) => new(value, null);
    public static SuperDropPassOnResult<T> Fail(SuperDropPassOnError error) => new(default, error);
}

/// <summary>The numbers of §23 in one place; <c>passon.json</c> pins them.</summary>
public static class SuperDropPassOn
{
    public const byte Version = 1;
    public const byte TypeQuestion = 1;
    public const byte TypeAnswer = 2;
    /// <summary>An envelope never holds more than this many bytes (outer header and sealed part).</summary>
    public const int MaxEnvelopeBytes = 2048;
    /// <summary>The outer header: version, type, number (16), hops, expiry (4), recipient token (12), sealed length (2).</summary>
    public const int HeaderBytes = 37;
    public const int NumberBytes = 16;
    public const int TokenBytes = SuperDropSignal.AdvertisedTokenBytes;
    /// <summary>The sealed part: an ephemeral key (65), the ciphertext, the tag (16).</summary>
    public const int SealOverhead = 65 + 16;
    /// <summary>The most the inner message may hold: 2048 − 37 − 81.</summary>
    public const int MaxInnerBytes = MaxEnvelopeBytes - HeaderBytes - SealOverhead;
    /// <summary>§23.3: a message is passed on at most 3 times (transmissions, the sender's own included): the number in the clear says how many remain.</summary>
    public const int MaxSteps = 3;
    public const byte InitialHops = MaxSteps - 1;
    /// <summary>§23.3: seconds an envelope lives, counted from the sent time.</summary>
    public const int Lifetime = 30;
    /// <summary>§23.3: how far ahead of a clock a time may be (clocks differ).</summary>
    public const int Skew = 5;

    internal static readonly byte[] SealDomain = SuperDropRadioBytes.Ascii("superdrop-passon-v1 salt");
    internal static readonly byte[] KeyInfo = SuperDropRadioBytes.Ascii("superdrop-passon-v1 key");
    internal static readonly byte[] SignDomain = SuperDropRadioBytes.Ascii("superdrop-passon-v1 sig");

    internal static uint UnixSeconds(DateTimeOffset now) => (uint)Math.Clamp(now.ToUnixTimeSeconds(), 0, uint.MaxValue);
}

/// <summary>The part of an envelope a relay reads. The recipient token is the 12 bytes a computer advertises (§20.2.1 after the magic).</summary>
public sealed record SuperDropPassOnHeader(byte Type, byte[] Number, byte Hops, uint Expiry, byte[] Recipient, int SealedLength)
{
    public string NumberHex => SuperDropRadioBytes.Hex(Number);

    /// <summary>What the seal authenticates: everything the relays leave alone (version, type, number, expiry, recipient), not the hops, which each relay lowers.</summary>
    internal byte[] Authenticated => SuperDropRadioBytes.Join([SuperDropPassOn.Version, Type], Number, SuperDropRadioBytes.U32(Expiry), Recipient);

    internal byte[] Bytes => SuperDropRadioBytes.Join(
        [SuperDropPassOn.Version, Type], Number, [Hops], SuperDropRadioBytes.U32(Expiry), Recipient, SuperDropRadioBytes.U16((ushort)SealedLength));

    public bool Equals(SuperDropPassOnHeader? other) =>
        other is not null && Type == other.Type && Hops == other.Hops && Expiry == other.Expiry && SealedLength == other.SealedLength
        && Number.AsSpan().SequenceEqual(other.Number) && Recipient.AsSpan().SequenceEqual(other.Recipient);

    public override int GetHashCode() => HashCode.Combine(Type, Hops, Expiry, SealedLength);
}

/// <summary>The outer envelope: header ‖ sealed. A relay parses only this and never the sealed part.</summary>
public sealed record SuperDropPassOnEnvelope(SuperDropPassOnHeader Header, byte[] Sealed)
{
    public byte[] Bytes => SuperDropRadioBytes.Join(Header.Bytes, Sealed);

    /// <summary>§23.2: the header and the sealed part must fill the bytes exactly; the sealed part holds at least the ephemeral key and the tag; the whole is ≤ 2048 bytes.</summary>
    public static SuperDropPassOnResult<SuperDropPassOnEnvelope> Parse(ReadOnlySpan<byte> data)
    {
        if (data.Length > SuperDropPassOn.MaxEnvelopeBytes) return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.TooLarge);
        var r = new SuperDropRadioBytes.Reader(data);
        if (!r.U8(out var version) || !r.U8(out var type) || !r.Take(SuperDropPassOn.NumberBytes, out var number) || !r.U8(out var hops)
            || !r.U32(out var expiry) || !r.Take(SuperDropPassOn.TokenBytes, out var recipient) || !r.U16(out var length))
            return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.Malformed);
        if (version != SuperDropPass_Version) return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.BadVersion);
        if (type != SuperDropPassOn.TypeQuestion && type != SuperDropPassOn.TypeAnswer) return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.BadType);
        if (hops > SuperDropPassOn.InitialHops) return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.Malformed);
        if (length < SuperDropPassOn.SealOverhead || length != r.Remaining || !r.Take(length, out var sealedPart))
            return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.Malformed);
        return new SuperDropPassOnEnvelope(new SuperDropPassOnHeader(type, number.ToArray(), hops, expiry, recipient.ToArray(), length), sealedPart.ToArray());
    }

    private const byte SuperDropPass_Version = SuperDropPassOn.Version;

    /// <summary>The same envelope with one fewer hop, for the next transmission. Null when none is left.</summary>
    public SuperDropPassOnEnvelope? Passed() => Header.Hops < 1 ? null : this with { Header = Header with { Hops = (byte)(Header.Hops - 1) } };

    public bool Equals(SuperDropPassOnEnvelope? other) => other is not null && Header.Equals(other.Header) && Sealed.AsSpan().SequenceEqual(other.Sealed);
    public override int GetHashCode() => Header.GetHashCode();
}

/// <summary>§23.4: ephemeral P-256 ECDH to the recipient's identity key → HKDF-SHA256 → AES-256-GCM. The sealed part is <c>epk (65) ‖ ciphertext ‖ tag (16)</c>.</summary>
public static class SuperDropPassOnSeal
{
    /// <summary>The 44 bytes the key schedule gives: a 256-bit key and a 96-bit nonce. The ephemeral key is new for every message, so the pair is used once.</summary>
    internal static (byte[] Key, byte[] Nonce) Material(byte[] sharedX, byte[] ephemeral, byte[] recipientKey)
    {
        var salt = SHA256.HashData(SuperDropRadioBytes.Join(SuperDropPassOn.SealDomain, ephemeral, recipientKey));
        var okm = HKDF.DeriveKey(HashAlgorithmName.SHA256, sharedX, 44, salt, SuperDropPassOn.KeyInfo);
        return (okm[..32], okm[32..44]);
    }

    /// <summary>Seal <paramref name="inner"/> to <paramref name="recipientKey"/> (X9.63). The header's sealed length is set here.</summary>
    public static SuperDropPassOnResult<SuperDropPassOnEnvelope> Seal(byte[] inner, byte[] recipientKey, SuperDropPassOnHeader header, ISuperDropEcdhKey? ephemeral = null)
    {
        if (inner.Length > SuperDropPassOn.MaxInnerBytes) return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.TooLarge);
        if (recipientKey.Length != 65) return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.BadKey);
        using var generated = ephemeral is null ? SuperDropEcKey.Generate() : null;
        var key = ephemeral ?? generated!;
        byte[] shared;
        try { shared = key.Agree(recipientKey); }
        catch (CryptographicException) { return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.BadKey); }
        var epk = key.PublicKey;
        var (aesKey, nonce) = Material(shared, epk, recipientKey);
        header = header with { SealedLength = epk.Length + inner.Length + 16 };
        var cipher = new byte[inner.Length];
        var tag = new byte[16];
        using (var aes = new AesGcm(aesKey, 16)) aes.Encrypt(nonce, inner, cipher, tag, header.Authenticated);
        return new SuperDropPassOnEnvelope(header, SuperDropRadioBytes.Join(epk, cipher, tag));
    }

    /// <summary>Open with the recipient's identity key. Any failure is <see cref="SuperDropPassOnError.DecryptFailed"/> (tampered, another computer's, another number): the reason is never told apart.</summary>
    public static SuperDropPassOnResult<byte[]> Open(SuperDropPassOnEnvelope envelope, ISuperDropIdentityKey identity)
    {
        var sealedPart = envelope.Sealed;
        if (sealedPart.Length < SuperDropPassOn.SealOverhead) return SuperDropPassOnResult<byte[]>.Fail(SuperDropPassOnError.DecryptFailed);
        try
        {
            var epk = sealedPart[..65];
            var shared = identity.Agree(epk);
            var (key, nonce) = Material(shared, epk, identity.PublicKey);
            var plain = new byte[sealedPart.Length - 65 - 16];
            using var aes = new AesGcm(key, 16);
            aes.Decrypt(nonce, sealedPart.AsSpan(65, plain.Length), sealedPart.AsSpan(sealedPart.Length - 16, 16), plain, envelope.Header.Authenticated);
            return plain;
        }
        catch (CryptographicException) { return SuperDropPassOnResult<byte[]>.Fail(SuperDropPassOnError.DecryptFailed); }
    }
}

// The inner messages

/// <summary>How a computer can be reached over a network (§23.5): given inside the seal so a relay never sees it.</summary>
public sealed record SuperDropPassOnAddress
{
    public byte[] Bytes { get; }
    private SuperDropPassOnAddress(byte[] bytes) => Bytes = bytes;
    /// <summary>4 or 16 bytes; null otherwise.</summary>
    public static SuperDropPassOnAddress? Make(byte[] bytes) => bytes.Length is 4 or 16 ? new SuperDropPassOnAddress((byte[])bytes.Clone()) : null;
    public byte Kind => Bytes.Length == 4 ? (byte)4 : (byte)6;

    /// <summary>An IPv4 address as the person reads it (192.168.1.7); IPv6 in colon-separated groups. Nothing is resolved.</summary>
    public string HostText
    {
        get
        {
            if (Bytes.Length == 4) return string.Join('.', Bytes);
            var groups = new List<string>();
            for (var i = 0; i < 16; i += 2) groups.Add(((Bytes[i] << 8) | Bytes[i + 1]).ToString("x"));
            return string.Join(':', groups);
        }
    }

    /// <summary>Parse a dotted IPv4 address; anything else is null.</summary>
    public static SuperDropPassOnAddress? ParseIPv4(string text)
    {
        var parts = text.Split('.');
        if (parts.Length != 4) return null;
        var bytes = new byte[4];
        for (var i = 0; i < 4; i++)
            if (!byte.TryParse(parts[i], System.Globalization.NumberStyles.None, null, out bytes[i]) || bytes[i].ToString() != parts[i]) return null;
        return Make(bytes);
    }

    public bool Equals(SuperDropPassOnAddress? other) => other is not null && Bytes.AsSpan().SequenceEqual(other.Bytes);
    public override int GetHashCode() => BitConverter.ToInt32(Bytes, 0);
}

/// <summary>What the sender of a passed-on question says (§23.5). The signature covers everything before it plus the recipient's ID, the message number and the type.</summary>
public sealed record SuperDropPassOnQuestion(
    byte[] IdentityKey, uint Sent, byte[] Reply, ushort Port, IReadOnlyList<SuperDropPassOnAddress> Addresses, uint Files, ulong TotalBytes, string Text, string Name)
{
    public const int MaxAddresses = 4;
    public const int MaxTextBytes = 120;
    public const int MaxNameBytes = 63;

    /// <summary>The bytes before the signature; null when a limit is broken.</summary>
    public byte[]? Unsigned()
    {
        var text = Encoding.UTF8.GetBytes(Text);
        var name = Encoding.UTF8.GetBytes(Name);
        if (IdentityKey.Length != 65 || Reply.Length != SuperDropPassOn.TokenBytes || Addresses.Count > MaxAddresses || text.Length > MaxTextBytes || name.Length > MaxNameBytes) return null;
        var parts = new List<byte[]>
        {
            IdentityKey, SuperDropRadioBytes.U32(Sent), Reply, SuperDropRadioBytes.U16(Port), new byte[] { (byte)Addresses.Count },
        };
        foreach (var a in Addresses) { parts.Add(new byte[] { a.Kind }); parts.Add(a.Bytes); }
        parts.Add(SuperDropRadioBytes.U32(Files));
        parts.Add(SuperDropRadioBytes.U64(TotalBytes));
        parts.Add(new byte[] { (byte)text.Length });
        parts.Add(text);
        parts.Add(new byte[] { (byte)name.Length });
        parts.Add(name);
        return SuperDropRadioBytes.Join(parts.ToArray());
    }

    internal static bool ReadAddresses(ref SuperDropRadioBytes.Reader r, int count, List<SuperDropPassOnAddress> into)
    {
        for (var i = 0; i < count; i++)
        {
            if (!r.U8(out var kind) || kind is not (4 or 6) || !r.Take(kind == 4 ? 4 : 16, out var raw) || SuperDropPassOnAddress.Make(raw.ToArray()) is not { } a) return false;
            into.Add(a);
        }
        return true;
    }

    public static SuperDropPassOnQuestion? Parse(ReadOnlySpan<byte> bytes)
    {
        var r = new SuperDropRadioBytes.Reader(bytes);
        if (!r.Take(65, out var key) || !r.U32(out var sent) || !r.Take(SuperDropPassOn.TokenBytes, out var reply) || !r.U16(out var port) || !r.U8(out var count) || count > MaxAddresses) return null;
        var addresses = new List<SuperDropPassOnAddress>();
        if (!ReadAddresses(ref r, count, addresses)) return null;
        if (!r.U32(out var files) || !r.U64(out var total) || !r.U8(out var tl) || tl > MaxTextBytes || !r.Take(tl, out var text)
            || !r.U8(out var nl) || nl > MaxNameBytes || !r.Take(nl, out var name) || r.Remaining != 0) return null;
        var strict = new UTF8Encoding(false, true);
        try { return new SuperDropPassOnQuestion(key.ToArray(), sent, reply.ToArray(), port, addresses, files, total, strict.GetString(text), strict.GetString(name)); }
        catch (ArgumentException) { return null; }
    }
}

/// <summary>What the receiver of a passed-on question answers (§23.6). The ticket is the receiver's: the sender presents it on the TLS line so the question is not asked twice.</summary>
public sealed record SuperDropPassOnAnswer(
    byte[] IdentityKey, uint Sent, byte[] Question, SuperDropPassOnAnswer.Verdicts Verdict, byte[] Ticket, ushort Port, IReadOnlyList<SuperDropPassOnAddress> Addresses)
{
    public enum Verdicts : byte { Accept = 1, Decline = 2, NoRoad = 3 }

    public byte[]? Unsigned()
    {
        if (IdentityKey.Length != 65 || Question.Length != SuperDropPassOn.NumberBytes || Ticket.Length != 16 || Addresses.Count > SuperDropPassOnQuestion.MaxAddresses) return null;
        var parts = new List<byte[]>
        {
            IdentityKey, SuperDropRadioBytes.U32(Sent), Question, new byte[] { (byte)Verdict }, Ticket, SuperDropRadioBytes.U16(Port), new byte[] { (byte)Addresses.Count },
        };
        foreach (var a in Addresses) { parts.Add(new byte[] { a.Kind }); parts.Add(a.Bytes); }
        return SuperDropRadioBytes.Join(parts.ToArray());
    }

    public static SuperDropPassOnAnswer? Parse(ReadOnlySpan<byte> bytes)
    {
        var r = new SuperDropRadioBytes.Reader(bytes);
        if (!r.Take(65, out var key) || !r.U32(out var sent) || !r.Take(SuperDropPassOn.NumberBytes, out var question) || !r.U8(out var raw) || raw is < 1 or > 3
            || !r.Take(16, out var ticket) || !r.U16(out var port) || !r.U8(out var count) || count > SuperDropPassOnQuestion.MaxAddresses) return null;
        var addresses = new List<SuperDropPassOnAddress>();
        if (!SuperDropPassOnQuestion.ReadAddresses(ref r, count, addresses) || r.Remaining != 0) return null;
        return new SuperDropPassOnAnswer(key.ToArray(), sent, question.ToArray(), (Verdicts)raw, ticket.ToArray(), port, addresses);
    }
}

/// <summary>Signing, sealing and opening a whole message (§23.4–§23.6).</summary>
public static class SuperDropPassOnMessage
{
    /// <summary>What the signature covers: <c>domain ‖ type ‖ number ‖ ID of the recipient ‖ the inner message before the signature</c>.</summary>
    public static byte[] SignedBytes(byte type, byte[] number, SuperDropId recipient, byte[] unsigned) =>
        SuperDropRadioBytes.Join(SuperDropPassOn.SignDomain, [type], number, recipient.Bytes.ToArray(), unsigned);

    /// <summary>Build a signed, sealed envelope. <paramref name="signature"/> lets a test pass a fixed one (a vector); null signs with <paramref name="identity"/>.</summary>
    public static SuperDropPassOnResult<SuperDropPassOnEnvelope> Make(
        byte type, byte[] number, byte[] unsigned, uint sent, byte[] recipientToken, byte[] recipientKey, ISuperDropIdentityKey identity,
        byte hops = SuperDropPassOn.InitialHops, byte[]? signature = null, ISuperDropEcdhKey? ephemeral = null)
    {
        if (number.Length != SuperDropPassOn.NumberBytes || recipientToken.Length != SuperDropPassOn.TokenBytes || SuperDropId.FromPublicKey(recipientKey) is not { } recipient)
            return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.Malformed);
        var sig = signature ?? identity.Sign(SignedBytes(type, number, recipient, unsigned));
        if (sig.Length != 64) return SuperDropPassOnResult<SuperDropPassOnEnvelope>.Fail(SuperDropPassOnError.BadSignature);
        var header = new SuperDropPassOnHeader(type, number, hops, unchecked(sent + (uint)SuperDropPassOn.Lifetime), recipientToken, 0);
        return SuperDropPassOnSeal.Seal(SuperDropRadioBytes.Join(unsigned, sig), recipientKey, header, ephemeral);
    }

    public sealed record Opened(byte Type, byte[] Number, SuperDropId Sender, byte[] SenderKey, byte[] Unsigned, uint Sent);

    /// <summary>
    /// Open, check the signature against the key inside (which must hash to <paramref name="expectedSender"/> when one is given), and check time: the sent time is not
    /// ahead of the clock by more than the skew, not older than the lifetime, and is the expiry minus the lifetime. <b>Replay by number is the caller's</b> (<see cref="SuperDropPassOnNumbers"/>).
    /// </summary>
    public static SuperDropPassOnResult<Opened> Open(SuperDropPassOnEnvelope envelope, ISuperDropIdentityKey identity, DateTimeOffset now, SuperDropId? expectedSender = null)
    {
        if (SuperDropId.FromPublicKey(identity.PublicKey) is not { } me) return SuperDropPassOnResult<Opened>.Fail(SuperDropPassOnError.BadKey);
        var opened = SuperDropPassOnSeal.Open(envelope, identity);
        if (!opened.IsSuccess) return SuperDropPassOnResult<Opened>.Fail(opened.Error!.Value);
        var inner = opened.Value!;
        if (inner.Length <= 65 + 4 + 64) return SuperDropPassOnResult<Opened>.Fail(SuperDropPassOnError.Malformed);
        var unsigned = inner[..^64];
        var signature = inner[^64..];
        var key = unsigned[..65];
        if (SuperDropId.FromPublicKey(key) is not { } sender) return SuperDropPassOnResult<Opened>.Fail(SuperDropPassOnError.BadKey);
        if (expectedSender is not null && expectedSender != sender) return SuperDropPassOnResult<Opened>.Fail(SuperDropPassOnError.WrongSender);
        if (!SuperDropEcKey.Verify(key, SignedBytes(envelope.Header.Type, envelope.Header.Number, me, unsigned), signature))
            return SuperDropPassOnResult<Opened>.Fail(SuperDropPassOnError.BadSignature);
        var r = new SuperDropRadioBytes.Reader(unsigned.AsSpan(65));
        if (!r.U32(out var sent)) return SuperDropPassOnResult<Opened>.Fail(SuperDropPassOnError.Malformed);
        if (envelope.Header.Expiry != unchecked(sent + (uint)SuperDropPassOn.Lifetime)) return SuperDropPassOnResult<Opened>.Fail(SuperDropPassOnError.Malformed);
        var t = SuperDropPassOn.UnixSeconds(now);
        if (sent > unchecked(t + (uint)SuperDropPassOn.Skew)) return SuperDropPassOnResult<Opened>.Fail(SuperDropPassOnError.FromTheFuture);
        if (t > envelope.Header.Expiry) return SuperDropPassOnResult<Opened>.Fail(SuperDropPassOnError.Expired);
        return new Opened(envelope.Header.Type, envelope.Header.Number, sender, key, unsigned, sent);
    }
}
