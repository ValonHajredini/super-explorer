using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// NB13 (rule book §20): the Bluetooth signal, a rotating token with no name in it, and who can tell whose it is. Pure: the clock and the
/// randomness are handed in.
/// </summary>
public static class SuperDropSignal
{
    /// <summary>§20.3.2: a token is valid for one epoch of 15 minutes.</summary>
    public const double EpochSeconds = 900.0;
    /// <summary>§20.2.1: the first four bytes of the advertised service UUID (<c>SDB1</c>).</summary>
    public static readonly byte[] Magic = [0x53, 0x44, 0x42, 0x31];
    public const int TokenBytes = 16;
    /// <summary>The part of the token an advertisement carries behind the magic (one 128-bit UUID = 4 + 12 bytes).</summary>
    public const int AdvertisedTokenBytes = 12;
    public const int AdvertisementBytes = 16;

    public static ulong Epoch(double unixSeconds) => (ulong)Math.Max(0, Math.Floor(unixSeconds / EpochSeconds));

    /// <summary>§20.3.3: first 16 bytes of HMAC-SHA256(S, "sd-ble-1" ‖ epoch as 8 bytes big-endian).</summary>
    public static byte[] Token(ReadOnlySpan<byte> key, ulong epoch)
    {
        var message = SuperDropRadioBytes.Join(SuperDropRadioBytes.Ascii("sd-ble-1"), SuperDropRadioBytes.U64(epoch));
        return HMACSHA256.HashData(key, message)[..TokenBytes];
    }

    /// <summary>What is put on the air: the magic and the first 12 bytes of the token (the 16 bytes of a service UUID).</summary>
    public static byte[] Advertisement(ReadOnlySpan<byte> key, ulong epoch) =>
        SuperDropRadioBytes.Join(Magic, Token(key, epoch)[..AdvertisedTokenBytes]);

    /// <summary>The 24 hex digits of the token part of an advertisement (what a line tells, §20.4.1).</summary>
    public static string AdvertisedTokenHex(ReadOnlySpan<byte> key, ulong epoch) => SuperDropRadioBytes.Hex(Token(key, epoch).AsSpan(0, AdvertisedTokenBytes));

    public static string Hex(ReadOnlySpan<byte> bytes) => SuperDropRadioBytes.Hex(bytes);
    public static byte[]? FromHex(string? text) => SuperDropRadioBytes.FromHex(text);

    /// <summary>Is this a Super Drop signal at all (16 bytes, the magic first)?</summary>
    public static bool IsSignal(ReadOnlySpan<byte> heard) => heard.Length == AdvertisementBytes && heard[..4].SequenceEqual(Magic);

    /// <summary>
    /// §20.3.4 (a): the computer whose held key makes <paramref name="heard"/> in epoch −1, 0 or +1 (the first ID in ascending text order);
    /// null = a stranger.
    /// </summary>
    public static string? Resolve(IReadOnlyDictionary<string, byte[]> held, double unixSeconds, ReadOnlySpan<byte> heard)
    {
        if (!IsSignal(heard)) return null;
        var now = Epoch(unixSeconds);
        var ids = held.Keys.ToList();
        ids.Sort(StringComparer.Ordinal);
        foreach (var id in ids)
            foreach (var e in new[] { unchecked(now - 1), now, unchecked(now + 1) })
                if (SuperDropRadioBytes.EqualInConstantTime(Advertisement(held[id], e), heard)) return id;
        return null;
    }

    /// <summary>§20.3.4 (b): the computer that told this exact advertisement (24 hex digits after the magic) for an epoch that is not over.</summary>
    public static string? Resolve(IReadOnlyDictionary<string, IReadOnlyList<string>> told, ReadOnlySpan<byte> heard)
    {
        if (!IsSignal(heard)) return null;
        var wanted = System.Text.Encoding.ASCII.GetBytes(Hex(heard[4..]));
        var ids = told.Keys.ToList();
        ids.Sort(StringComparer.Ordinal);
        foreach (var id in ids)
            foreach (var text in told[id])
                if (SuperDropRadioBytes.EqualInConstantTime(System.Text.Encoding.ASCII.GetBytes(text), wanted)) return id;
        return null;
    }

    public static bool EqualInConstantTime(ReadOnlySpan<byte> a, ReadOnlySpan<byte> b) => SuperDropRadioBytes.EqualInConstantTime(a, b);

    /// <summary>A random signal key S (32 bytes).</summary>
    public static byte[] MakeKey() => RandomNumberGenerator.GetBytes(32);
}

/// <summary>
/// The signal key S of this computer and the keys of the computers that handed theirs over (§20.3.1, §20.3.5, §20.3.6), in one file only the
/// app writes. The login helper never opens it.
/// </summary>
public sealed class SuperDropSignalKeys
{
    public const int MaxHeld = 2000;

    [JsonPropertyName("own")] public string? Own { get; set; }
    [JsonPropertyName("held")] public Dictionary<string, string> Held { get; set; } = new();

    [JsonIgnore] public byte[]? OwnKey => Own is null ? null : SuperDropRadioBytes.FromHex(Own);

    public Dictionary<string, byte[]> HeldKeys()
    {
        var keys = new Dictionary<string, byte[]>();
        foreach (var (id, text) in Held)
            if (SuperDropRadioBytes.FromHex(text) is { Length: 32 } bytes) keys[id] = bytes;
        return keys;
    }

    /// <summary>A key as the hello writes it: 64 lower-case hex digits, nothing else.</summary>
    public static byte[]? Parse(string? text) => SuperDropRadioBytes.IsLowerHex(text, 64) ? SuperDropRadioBytes.FromHex(text) : null;
}

/// <summary>Where the keys' bytes live. The Shell's implementation is a file only the current user can read, replaced atomically.</summary>
public interface ISuperDropSignalFile
{
    byte[]? Read();
    void Write(byte[] data);
}

/// <summary>Reading and writing the keys. Thread-safe; a damaged file reads as no keys (a new own key is made when one is needed).</summary>
public sealed class SuperDropSignalStore
{
    private readonly ISuperDropSignalFile _file;
    private readonly object _lock = new();
    private SuperDropSignalKeys? _cache;

    public SuperDropSignalStore(ISuperDropSignalFile file) => _file = file;

    private SuperDropSignalKeys Read()
    {
        if (_cache is not null) return _cache;
        SuperDropSignalKeys? value = null;
        try { if (_file.Read() is { } data) value = JsonSerializer.Deserialize<SuperDropSignalKeys>(data); }
        catch (Exception e) when (e is JsonException or NotSupportedException) { value = null; }
        _cache = value ?? new SuperDropSignalKeys();
        _cache.Held ??= new();
        return _cache;
    }

    private void Write(SuperDropSignalKeys value)
    {
        _cache = value;
        _file.Write(JsonSerializer.SerializeToUtf8Bytes(value));
    }

    /// <summary>This computer's S; made (and kept) the first time it is asked for.</summary>
    public byte[] Own()
    {
        lock (_lock)
        {
            var value = Read();
            if (value.OwnKey is { Length: 32 } key) return key;
            key = SuperDropSignal.MakeKey();
            value.Own = SuperDropRadioBytes.Hex(key);
            Write(value);
            return key;
        }
    }

    /// <summary>§20.3.6: a new S for this computer (the old one stops resolving it).</summary>
    public byte[] RotateOwn()
    {
        lock (_lock)
        {
            var value = Read();
            var key = SuperDropSignal.MakeKey();
            value.Own = SuperDropRadioBytes.Hex(key);
            Write(value);
            return key;
        }
    }

    public Dictionary<string, byte[]> Held() { lock (_lock) return Read().HeldKeys(); }
    public byte[]? OwnIfAny() { lock (_lock) return Read().OwnKey is { Length: 32 } k ? k : null; }

    /// <summary>§20.3.5: store (or replace) the S a trusted computer handed over.</summary>
    public void SetHeld(string id, byte[] key)
    {
        lock (_lock)
        {
            var value = Read();
            if (key.Length != 32 || (!value.Held.ContainsKey(id) && value.Held.Count >= SuperDropSignalKeys.MaxHeld)) return;
            value.Held[id] = SuperDropRadioBytes.Hex(key);
            Write(value);
        }
    }

    /// <summary>§20.3.6: forget the S of a computer that is no longer trusted.</summary>
    public void Forget(string id)
    {
        lock (_lock)
        {
            var value = Read();
            if (value.Held.Remove(id)) Write(value);
        }
    }

    /// <summary>
    /// §20.3.6, both halves at once: the person stopped trusting or blocked <paramref name="id"/>. The S held for it is deleted and this computer
    /// gets a new S (the old one resolves nothing of its new advertisements). The caller hands the returned key to every computer still trusted.
    /// </summary>
    public byte[] Withdraw(string id)
    {
        lock (_lock)
        {
            var value = Read();
            value.Held.Remove(id);
            var key = SuperDropSignal.MakeKey();
            value.Own = SuperDropRadioBytes.Hex(key);
            Write(value);
            return key;
        }
    }

    /// <summary>Keep only the keys of these computers (the trusted ones).</summary>
    public void KeepOnly(ISet<string> ids)
    {
        lock (_lock)
        {
            var value = Read();
            var before = value.Held.Count;
            value.Held = value.Held.Where(p => ids.Contains(p.Key)).ToDictionary(p => p.Key, p => p.Value);
            if (value.Held.Count != before) Write(value);
        }
    }
}

/// <summary>The Bluetooth members of a hello (§20.3.5, §20.4.1): <c>sig</c>, <c>sk</c>, <c>be</c>, <c>bt</c>.</summary>
public sealed record SuperDropHelloSignal(bool SignalLine = false, byte[]? Key = null, ulong? Epoch = null, IReadOnlyList<string>? Tokens = null)
{
    public bool IsEmpty => !SignalLine && Key is null && Epoch is null;

    /// <summary>What a hello says of Bluetooth. Bad members are ignored, never an error (§9.8).</summary>
    public static SuperDropHelloSignal Parse(JsonElement hello)
    {
        if (hello.ValueKind != JsonValueKind.Object || !hello.TryGetProperty("t", out var t) || t.ValueKind != JsonValueKind.String || t.GetString() != "hello")
            return new SuperDropHelloSignal();
        var line = hello.TryGetProperty("sig", out var sig) && SuperDropNearRules.IntegerOf(sig) == 1;
        byte[]? key = null;
        if (hello.TryGetProperty("sk", out var sk) && sk.ValueKind == JsonValueKind.String) key = SuperDropSignalKeys.Parse(sk.GetString());
        ulong? epoch = null;
        IReadOnlyList<string>? tokens = null;
        if (hello.TryGetProperty("be", out var be) && SuperDropNearRules.IntegerOf(be) is { } e and >= 0
            && hello.TryGetProperty("bt", out var bt) && bt.ValueKind == JsonValueKind.Array && bt.GetArrayLength() == 2)
        {
            var list = bt.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String).Select(x => x.GetString()!).Where(s => SuperDropRadioBytes.IsLowerHex(s, 24)).ToList();
            if (list.Count == 2) { epoch = (ulong)e; tokens = list; }
        }
        return new SuperDropHelloSignal(line, key, epoch, tokens);
    }
}

/// <summary>The rules of §20.3.5–§20.3.7 for what a hello may carry, in one place.</summary>
public static class SuperDropSignalHandOver
{
    /// <summary>S travels only inside the authenticated line, only to a computer this one trusts, and never while this one is Nobody.</summary>
    public static bool MaySendKey(bool peerIsTrustedByMe, bool visibilityIsNobody) => peerIsTrustedByMe && !visibilityIsNobody;

    /// <summary>A reader stores a key only from a computer it trusts (the ID TLS proved).</summary>
    public static bool MayStoreKey(bool senderIsTrustedByMe) => senderIsTrustedByMe;

    /// <summary>§20.4.1: the tokens are told only to a computer that may see this one, and only while advertising runs.</summary>
    public static bool MayTellTokens(bool peerMaySeeMe, bool advertising, bool visibilityIsNobody) => peerMaySeeMe && advertising && !visibilityIsNobody;
}
