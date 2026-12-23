using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// A Wi-Fi password as the program holds it: bytes, never a string it keeps, never printed. <b>Nothing prints, logs, reflects or encodes it</b>:
/// <see cref="ToString"/> says only that there is one (§21.9). <see cref="Wipe"/> overwrites the bytes.
/// </summary>
[JsonConverter(typeof(SuperDropWifiSecretJsonConverter))]
public sealed class SuperDropWifiSecret
{
    private readonly object _lock = new();
    private byte[] _storage;

    public SuperDropWifiSecret(byte[] bytes) => _storage = (byte[])bytes.Clone();
    public SuperDropWifiSecret(string text) : this(Encoding.UTF8.GetBytes(text)) { }

    /// <summary>Whether anything is held (not how much).</summary>
    public bool IsEmpty { get { lock (_lock) return _storage.Length == 0; } }

    /// <summary>
    /// The bytes, for the one place that needs them (writing the message, the join call). The array is a copy that is overwritten with zeros when
    /// the call returns: copy out what must stay (and do not keep it).
    /// </summary>
    public T WithBytes<T>(Func<byte[], T> use)
    {
        byte[] copy;
        lock (_lock) copy = (byte[])_storage.Clone();
        try { return use(copy); }
        finally { CryptographicOperations.ZeroMemory(copy); }
    }

    /// <summary>The password as text for an API that only takes text (the WLAN profile). Do not keep the string.</summary>
    public T WithText<T>(Func<string, T> use) => WithBytes(b => use(Encoding.UTF8.GetString(b)));

    /// <summary>Overwrites and forgets the password.</summary>
    public void Wipe()
    {
        lock (_lock)
        {
            CryptographicOperations.ZeroMemory(_storage);
            _storage = [];
        }
    }

    public override string ToString() => "<Wi-Fi password>";
}

internal sealed class SuperDropWifiSecretJsonConverter : JsonConverter<SuperDropWifiSecret>
{
    public override SuperDropWifiSecret Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) => throw new NotSupportedException("A password is never read from JSON.");
    public override void Write(Utf8JsonWriter writer, SuperDropWifiSecret value, JsonSerializerOptions options) => writer.WriteStringValue("redacted");
}

/// <summary>What kind of network a computer is on, as far as sharing goes (§21.5).</summary>
public enum SuperDropWifiKind
{
    Open,
    /// <summary>WPA / WPA2 / WPA3 personal (and a transition mode): one password for everybody.</summary>
    Personal,
    /// <summary>802.1X / a personal login: it cannot be shared.</summary>
    Enterprise,
    /// <summary>WEP, dynamic WEP: refused, they are not safe and not offered.</summary>
    Unsupported,
    /// <summary>Something this program does not know: the person says which of Open / Personal it is.</summary>
    Unknown,
}

public static class SuperDropWifiKinds
{
    public static string Word(this SuperDropWifiKind kind) => kind switch
    {
        SuperDropWifiKind.Open => "open", SuperDropWifiKind.Personal => "personal", SuperDropWifiKind.Enterprise => "enterprise",
        SuperDropWifiKind.Unsupported => "unsupported", _ => "unknown",
    };

    /// <summary>From CoreWLAN's <c>CWSecurity</c> raw value (§21.5; what the samples run).</summary>
    public static SuperDropWifiKind ClassifyCwSecurity(long raw) => raw switch
    {
        0 or 14 or 15 => SuperDropWifiKind.Open,
        2 or 3 or 4 or 5 or 11 or 13 => SuperDropWifiKind.Personal,
        7 or 8 or 9 or 10 or 12 => SuperDropWifiKind.Enterprise,
        1 or 6 => SuperDropWifiKind.Unsupported,
        _ => SuperDropWifiKind.Unknown,
    };

    /// <summary>
    /// From Windows' <c>DOT11_AUTH_ALGORITHM</c> and <c>DOT11_CIPHER_ALGORITHM</c> of a network (§21.8): open, shared key (WEP), WPA (enterprise), WPA-PSK,
    /// WPA-None, RSNA (WPA2 enterprise), RSNA-PSK (WPA2 personal), WPA3 (enterprise 192-bit), WPA3-SAE (personal), OWE (open), WPA3-enterprise.
    /// </summary>
    public static SuperDropWifiKind ClassifyDot11(uint authAlgorithm, uint cipherAlgorithm) => authAlgorithm switch
    {
        1 => cipherAlgorithm is 0x01 or 0x05 or 0x101 ? SuperDropWifiKind.Unsupported : SuperDropWifiKind.Open,   // open; WEP over open auth is WEP
        2 => SuperDropWifiKind.Unsupported,                                 // shared key = WEP
        3 or 6 or 8 or 11 => SuperDropWifiKind.Enterprise,
        4 or 7 or 9 => SuperDropWifiKind.Personal,
        10 => SuperDropWifiKind.Open,                                       // OWE: encrypted but no password
        _ => SuperDropWifiKind.Unknown,
    };
}

/// <summary>What a share is allowed to carry over the wire: only these two (§21.5).</summary>
public enum SuperDropWifiSecurity { Open, Personal }

/// <summary>What is offered before any password travels: the name, the kind, and whether a login page follows.</summary>
public sealed record SuperDropWifiOffer(string Ssid, SuperDropWifiSecurity Security, bool Portal = false);

/// <summary>The one message that holds the password (§21.4): the offer's facts and the secret.</summary>
public sealed record SuperDropWifiPayload(SuperDropWifiOffer Offer, SuperDropWifiSecret Secret);

/// <summary>Why a join did not work, said by the joiner after the password arrived (§21.6).</summary>
public enum SuperDropWifiJoinFailure { WrongPassword, NotFound, OutOfRange, Failed, Refused }

public static class SuperDropWifiJoinFailures
{
    public static string Word(this SuperDropWifiJoinFailure f) => f switch
    {
        SuperDropWifiJoinFailure.WrongPassword => "wrongPassword", SuperDropWifiJoinFailure.NotFound => "notFound", SuperDropWifiJoinFailure.OutOfRange => "outOfRange",
        SuperDropWifiJoinFailure.Refused => "refused", _ => "failed",
    };

    public static SuperDropWifiJoinFailure? FromWord(string? word) => word switch
    {
        "wrongPassword" => SuperDropWifiJoinFailure.WrongPassword, "notFound" => SuperDropWifiJoinFailure.NotFound, "outOfRange" => SuperDropWifiJoinFailure.OutOfRange,
        "failed" => SuperDropWifiJoinFailure.Failed, "refused" => SuperDropWifiJoinFailure.Refused, _ => null,
    };
}

/// <summary>What travels inside a sealed frame (§21.4).</summary>
public abstract record SuperDropSharePlain
{
    public sealed record Offer(SuperDropWifiOffer Value) : SuperDropSharePlain;
    public sealed record Pair(SharePairMessage Value) : SuperDropSharePlain;
    public sealed record Ack : SuperDropSharePlain;
    /// <summary>The join ended: null = joined.</summary>
    public sealed record Joined(SuperDropWifiJoinFailure? Failure) : SuperDropSharePlain;
    public sealed record Secret(SuperDropWifiPayload Payload) : SuperDropSharePlain;
}

public static class SuperDropShareMessages
{
    public const int Version = 1;
    public const byte SecretTag = 0x01;
    public const int MaxJsonBytes = 4096;

    private static string Quote(string text)
    {
        var sb = new StringBuilder("\"");
        foreach (var rune in text.EnumerateRunes())
        {
            switch (rune.Value)
            {
                case '"': sb.Append("\\\""); break;
                case '\\': sb.Append("\\\\"); break;
                case '\n': sb.Append("\\n"); break;
                case '\r': sb.Append("\\r"); break;
                case '\t': sb.Append("\\t"); break;
                case < 0x20: sb.Append("\\u").Append(rune.Value.ToString("x4")); break;
                default: sb.Append(rune.ToString()); break;
            }
        }
        return sb.Append('"').ToString();
    }

    /// <summary>The bytes to seal. A secret is the binary form of §21.4: its bytes are the caller's to wipe once sealed.</summary>
    public static byte[] Encode(SuperDropSharePlain message)
    {
        switch (message)
        {
            case SuperDropSharePlain.Offer o:
            {
                var text = $"{{\"t\":\"wifioffer\",\"v\":{Version},\"ssid\":{Quote(o.Value.Ssid)},\"sec\":\"{(o.Value.Security == SuperDropWifiSecurity.Open ? "open" : "personal")}\"";
                if (o.Value.Portal) text += ",\"portal\":true";
                return Encoding.UTF8.GetBytes(text + "}");
            }
            case SuperDropSharePlain.Pair p: return SharePairJson.Bytes(p.Value);
            case SuperDropSharePlain.Ack: return Encoding.UTF8.GetBytes("{\"t\":\"wifiack\"}");
            case SuperDropSharePlain.Joined j:
                return Encoding.UTF8.GetBytes(j.Failure is { } f ? $"{{\"t\":\"wifijoined\",\"ok\":false,\"why\":\"{f.Word()}\"}}" : "{\"t\":\"wifijoined\",\"ok\":true}");
            case SuperDropSharePlain.Secret s:
            {
                var ssid = Encoding.UTF8.GetBytes(s.Payload.Offer.Ssid);
                return s.Payload.Secret.WithBytes(password => SuperDropRadioBytes.Join(
                    [SecretTag, (byte)(s.Payload.Offer.Security == SuperDropWifiSecurity.Open ? 0 : 1), (byte)(s.Payload.Offer.Portal ? 1 : 0), (byte)ssid.Length],
                    ssid, [(byte)(password.Length >> 8), (byte)password.Length], password));
            }
            default: throw new ArgumentOutOfRangeException(nameof(message));
        }
    }

    /// <summary>The message in the bytes, or null (<see cref="SuperDropShareError.BadMessage"/>).</summary>
    public static SuperDropSharePlain? Decode(ReadOnlySpan<byte> bytes)
    {
        if (bytes.Length == 0) return null;
        if (bytes[0] == SecretTag) return DecodeSecret(bytes);
        if (bytes[0] != (byte)'{' || bytes.Length > MaxJsonBytes) return null;
        try
        {
            using var doc = JsonDocument.Parse(bytes.ToArray());
            var o = doc.RootElement;
            if (o.ValueKind != JsonValueKind.Object || !o.TryGetProperty("t", out var t) || t.ValueKind != JsonValueKind.String) return null;
            switch (t.GetString())
            {
                case "wifioffer":
                {
                    if (!o.TryGetProperty("v", out var v) || SuperDropNearRules.IntegerOf(v) != Version) return null;
                    if (!o.TryGetProperty("ssid", out var ssid) || ssid.ValueKind != JsonValueKind.String || !o.TryGetProperty("sec", out var sec) || sec.ValueKind != JsonValueKind.String) return null;
                    var security = sec.GetString() switch { "open" => (SuperDropWifiSecurity?)SuperDropWifiSecurity.Open, "personal" => SuperDropWifiSecurity.Personal, _ => null };
                    if (security is null) return null;
                    var portal = o.TryGetProperty("portal", out var p) && p.ValueKind == JsonValueKind.True;
                    return new SuperDropSharePlain.Offer(new SuperDropWifiOffer(ssid.GetString()!, security.Value, portal));
                }
                case "wifiack": return new SuperDropSharePlain.Ack();
                case "wifijoined":
                {
                    if (!o.TryGetProperty("ok", out var ok) || ok.ValueKind is not (JsonValueKind.True or JsonValueKind.False)) return null;
                    if (ok.GetBoolean()) return new SuperDropSharePlain.Joined(null);
                    var why = o.TryGetProperty("why", out var w) && w.ValueKind == JsonValueKind.String ? SuperDropWifiJoinFailures.FromWord(w.GetString()) : null;
                    return new SuperDropSharePlain.Joined(why ?? SuperDropWifiJoinFailure.Failed);
                }
                case "pair" or "pairnonce" or "pairopen" or "pairmatch":
                    return SharePairJson.Decode(o) is { } pair ? new SuperDropSharePlain.Pair(pair) : null;
                default: return null;
            }
        }
        catch (JsonException) { return null; }
    }

    private static SuperDropSharePlain? DecodeSecret(ReadOnlySpan<byte> bytes)
    {
        if (bytes.Length < 6 || bytes[1] > 1 || (bytes[2] & 0xfe) != 0) return null;
        var security = bytes[1] == 0 ? SuperDropWifiSecurity.Open : SuperDropWifiSecurity.Personal;
        var ssidLength = bytes[3];
        if (bytes.Length < 4 + ssidLength + 2) return null;
        string ssid;
        try { ssid = new UTF8Encoding(false, true).GetString(bytes.Slice(4, ssidLength)); }
        catch (ArgumentException) { return null; }
        var passwordLength = bytes[4 + ssidLength] << 8 | bytes[5 + ssidLength];
        if (bytes.Length != 6 + ssidLength + passwordLength) return null;
        var secret = new SuperDropWifiSecret(bytes[(6 + ssidLength)..].ToArray());
        return new SuperDropSharePlain.Secret(new SuperDropWifiPayload(new SuperDropWifiOffer(ssid, security, (bytes[2] & 1) == 1), secret));
    }
}

/// <summary>The shape of a name and a password (§21.4). These say what is wrong, never what the password was.</summary>
public static class SuperDropShareRules
{
    public enum SsidProblem { Empty, TooLong, BadCharacters }
    public enum PasswordProblem { Empty, TooShort, TooLong, BadCharacters }

    /// <summary>A network name: 1…32 bytes of UTF-8, no NUL or control character.</summary>
    public static SsidProblem? SsidIssue(string ssid)
    {
        var count = Encoding.UTF8.GetByteCount(ssid);
        if (count == 0) return SsidProblem.Empty;
        if (count > 32) return SsidProblem.TooLong;
        foreach (var rune in ssid.EnumerateRunes()) if (rune.Value < 0x20 || rune.Value == 0x7f) return SsidProblem.BadCharacters;
        return null;
    }

    /// <summary>WPA / WPA2 / WPA3 personal: a passphrase of 8…63 bytes of UTF-8 with no control character, or exactly 64 hexadecimal digits (a raw key).</summary>
    public static PasswordProblem? PasswordIssue(ReadOnlySpan<byte> bytes)
    {
        if (bytes.Length == 0) return PasswordProblem.Empty;
        foreach (var b in bytes) if (b < 0x20 || b == 0x7f) return PasswordProblem.BadCharacters;
        if (bytes.Length == 64)
        {
            var allHex = true;
            foreach (var b in bytes) if (!(b is >= (byte)'0' and <= (byte)'9' or >= (byte)'a' and <= (byte)'f' or >= (byte)'A' and <= (byte)'F')) { allHex = false; break; }
            if (allHex) return null;
        }
        if (bytes.Length < 8) return PasswordProblem.TooShort;
        if (bytes.Length > 63) return PasswordProblem.TooLong;
        try { _ = new UTF8Encoding(false, true).GetString(bytes); }
        catch (ArgumentException) { return PasswordProblem.BadCharacters; }
        return null;
    }

    public static PasswordProblem? PasswordIssue(string text) => PasswordIssue(Encoding.UTF8.GetBytes(text));

    /// <summary>What a kind of network allows the sheet to do.</summary>
    public abstract record Plan
    {
        /// <summary>Ask for the password (personal), or for nothing (open).</summary>
        public sealed record Share(SuperDropWifiSecurity Security) : Plan;
        /// <summary>Say why, ask nothing.</summary>
        public sealed record Refuse(SuperDropWifiKind Kind) : Plan;
        /// <summary>The kind could not be told: the person chooses Personal or Open.</summary>
        public sealed record Choose : Plan;
    }

    public static Plan PlanFor(SuperDropWifiKind kind) => kind switch
    {
        SuperDropWifiKind.Open => new Plan.Share(SuperDropWifiSecurity.Open),
        SuperDropWifiKind.Personal => new Plan.Share(SuperDropWifiSecurity.Personal),
        SuperDropWifiKind.Enterprise or SuperDropWifiKind.Unsupported => new Plan.Refuse(kind),
        _ => new Plan.Choose(),
    };
}

/// <summary>The words of Wi-Fi sharing (§21), in one place for the app, the notification and the tests. Windows' words: "PC" for "Mac", "Windows" for "macOS".</summary>
public static class SuperDropShareText
{
    public const string NotSent = "The password was not sent.";
    public const string LocationSentence = "To fill in your Wi-Fi name, Windows may ask for Location access.";
    public const string JoinerLocationSentence = "To look for this Wi-Fi by its name, Windows may ask for Location access.";
    public const string JoinerLocationRefused = "Location access is off for Super Explorer, so Windows may not let it look for Wi-Fi networks. You can turn it on in Settings ▸ Privacy ▸ Location, then ask to share again.";
    public const string Enterprise = "This Wi-Fi uses a personal login, so it can’t be shared.";
    public const string Unsupported = "This Wi-Fi uses an old kind of security (WEP) that isn’t safe to share.";
    public const string OpenNote = "This Wi-Fi has no password. Only its name is shared.";
    public const string PortalAfterJoin = "Finish the hotel’s login page in your browser.";

    public static string KeepWarning(string computer) => $"{computer} will keep this password until you change it. For visitors, share a guest Wi-Fi.";
    public static string JoinTitle(string computer, string ssid) => $"{computer} wants to share the Wi-Fi “{ssid}”";
    public static string CodeLine(string code) => $"Code {code}";
    public static string AskThem(string code, string computer) => $"Code {code} — check that {computer} shows the same";
    public static string WaitingForThem(string computer) => $"Waiting for {computer} to confirm…";
    public static string SharedLine(string ssid, string computer) => $"Shared the Wi-Fi “{ssid}” with {computer}.";
    public static string JoinedLine(string ssid) => $"Joined “{ssid}”.";
    public static string CouldNotOpen(string computer) => $"Couldn’t open a Bluetooth connection to {computer}.";
    public static string SentUnconfirmed(string computer) => $"The password was sent, but {computer} did not confirm it.";

    public static string SsidProblemText(SuperDropShareRules.SsidProblem p) => p switch
    {
        SuperDropShareRules.SsidProblem.Empty => "Type the name of the Wi-Fi.",
        SuperDropShareRules.SsidProblem.TooLong => "A Wi-Fi name can be at most 32 bytes long.",
        _ => "A Wi-Fi name can’t hold control characters.",
    };

    public static string PasswordProblemText(SuperDropShareRules.PasswordProblem p) => p switch
    {
        SuperDropShareRules.PasswordProblem.Empty => "Type the Wi-Fi password.",
        SuperDropShareRules.PasswordProblem.TooShort => "A Wi-Fi password has at least 8 characters.",
        SuperDropShareRules.PasswordProblem.TooLong => "A Wi-Fi password has at most 63 characters (or exactly 64 hexadecimal digits).",
        _ => "A Wi-Fi password can’t hold control characters.",
    };

    /// <summary>What the joiner reads when the password arrived and joining did not work.</summary>
    public static string JoinFailure(SuperDropWifiJoinFailure f, string ssid) => f switch
    {
        SuperDropWifiJoinFailure.WrongPassword => $"The password for “{ssid}” was not accepted. Ask for the right password and share again.",
        SuperDropWifiJoinFailure.NotFound => $"“{ssid}” was not found. It may be hidden or out of range.",
        SuperDropWifiJoinFailure.OutOfRange => $"“{ssid}” is too far away to join.",
        SuperDropWifiJoinFailure.Refused => $"Windows didn’t allow Super Explorer to join “{ssid}”.",
        _ => $"This PC couldn’t join “{ssid}”.",
    };

    /// <summary>What the sharer reads when the other side reported a failed join.</summary>
    public static string SharerJoinFailure(SuperDropWifiJoinFailure f, string ssid, string computer) => $"{computer} couldn’t join “{ssid}”. " + JoinFailure(f, ssid);
}
