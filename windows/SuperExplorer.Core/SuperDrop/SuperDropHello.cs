using System.Globalization;
using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>The system a Super Drop computer runs (the hello's <c>os</c>, §2.1). Anything else is shown as "Computer", never rejected.</summary>
public readonly record struct SuperDropOS(string Token)
{
    public static readonly SuperDropOS Mac = new("mac");
    public static readonly SuperDropOS Windows = new("win");
    public bool IsMac => Token == "mac";
    public bool IsWindows => Token == "win";
    public static SuperDropOS FromToken(string token) => new(token);
}

/// <summary>Why a TXT record is not a Super Drop computer (§2.3).</summary>
public enum SuperDropHelloRejection { Malformed, NotSuperDrop, BadVersion, BadId }

public static class SuperDropHelloRejections
{
    /// <summary>The names the samples use.</summary>
    public static string Reason(this SuperDropHelloRejection r) => r switch
    {
        SuperDropHelloRejection.Malformed => "malformed",
        SuperDropHelloRejection.NotSuperDrop => "not-super-drop",
        SuperDropHelloRejection.BadVersion => "bad-version",
        _ => "bad-id",
    };
}

/// <summary>What the hello says about who may see the computer (§16.2). A computer that shows itself to nobody announces nothing at all.</summary>
public enum SuperDropWireVisibility { Everyone, TrustedOnly }

/// <summary>The result of reading a TXT record: a hello, or the reason it is none.</summary>
public sealed record SuperDropHelloReading(SuperDropHello? Hello, SuperDropHelloRejection? Rejection)
{
    public bool IsHello => Hello is not null;
}

/// <summary>Strict UTF-8, no repair, and a byte order mark is the character U+FEFF (§2.3).</summary>
internal static class SuperDropHelloText
{
    private static readonly UTF8Encoding Strict = new(false, true);

    public static string? StrictUtf8(ReadOnlySpan<byte> bytes)
    {
        try { return Strict.GetString(bytes); } catch (ArgumentException) { return null; }
    }

    public static string AsciiLower(string text)
    {
        var chars = text.ToCharArray();
        for (var i = 0; i < chars.Length; i++) if (chars[i] is >= 'A' and <= 'Z') chars[i] = (char)(chars[i] + 32);
        return new string(chars);
    }

    public static int Utf8Length(Rune rune) => rune.Utf8SequenceLength;
}

/// <summary>Names on the wire (§2.2).</summary>
public static class SuperDropName
{
    public const int MaxNameBytes = 63;
    public const int MaxModelBytes = 31;

    public static string Fallback(SuperDropId id) => "Computer " + id.Short;

    /// <summary>Control characters (Cc), the bidi overrides and isolates (U+202A…202E, U+2066…2069) removed; White_Space trimmed from both ends.</summary>
    public static string Clean(string text)
    {
        var sb = new StringBuilder(text.Length);
        foreach (var rune in text.EnumerateRunes())
            if (!IsDropped(rune)) sb.Append(rune.ToString());
        return Trim(sb.ToString());
    }

    private static bool IsDropped(Rune r) =>
        Rune.GetUnicodeCategory(r) == UnicodeCategory.Control || r.Value is >= 0x202A and <= 0x202E or >= 0x2066 and <= 0x2069;

    private static bool IsWhiteSpace(Rune r) => Rune.IsWhiteSpace(r);

    private static string Trim(string text)
    {
        var runes = text.EnumerateRunes().ToList();
        var from = 0;
        var to = runes.Count;
        while (from < to && IsWhiteSpace(runes[from])) from++;
        while (to > from && IsWhiteSpace(runes[to - 1])) to--;
        var sb = new StringBuilder();
        for (var i = from; i < to; i++) sb.Append(runes[i].ToString());
        return sb.ToString();
    }

    /// <summary>What a computer announces as <c>n</c>: cleaned, cut to 63 UTF-8 bytes on a scalar boundary, trimmed again; "Computer" when nothing is left.</summary>
    public static string ForWire(string name)
    {
        var cleaned = Clean(name);
        var sb = new StringBuilder();
        var bytes = 0;
        foreach (var rune in cleaned.EnumerateRunes())
        {
            var size = rune.Utf8SequenceLength;
            if (bytes + size > MaxNameBytes) break;
            sb.Append(rune.ToString());
            bytes += size;
        }
        var result = Trim(sb.ToString());
        return result.Length == 0 ? "Computer" : result;
    }

    /// <summary>What a receiver shows for the bytes of <c>n</c>: not UTF-8 or empty after cleaning gives null (the caller uses the fallback).</summary>
    public static string? FromWire(ReadOnlySpan<byte> data)
    {
        var text = SuperDropHelloText.StrictUtf8(data);
        if (text is null) return null;
        var cleaned = Clean(text);
        return cleaned.Length == 0 ? null : ForWire(cleaned);
    }

    /// <summary><c>md</c>: printable ASCII, spaces trimmed from both ends, at most 31 bytes; anything else is no model.</summary>
    public static string? Model(string? text)
    {
        if (text is null) return null;
        var bytes = Encoding.UTF8.GetBytes(text);
        var from = 0;
        var to = bytes.Length;
        while (from < to && bytes[from] == 0x20) from++;
        while (to > from && bytes[to - 1] == 0x20) to--;
        var trimmed = bytes[from..to];
        if (trimmed.Length == 0 || trimmed.Length > MaxModelBytes) return null;
        if (trimmed.Any(b => b < 0x20 || b > 0x7E)) return null;
        return Encoding.ASCII.GetString(trimmed);
    }

    /// <summary>A typed name for this computer's own profile (§17.6): cleaned and cut; nothing left is null (use the computer name).</summary>
    public static string? Normalized(string text)
    {
        var cleaned = Clean(text);
        return cleaned.Length == 0 ? null : ForWire(cleaned);
    }
}

/// <summary>The app's version as the hello says it (<c>av</c>, §2.1/§19.4).</summary>
public static class SuperDropAppVersion
{
    public const int MaxLength = 16;

    public static string? Valid(string text)
    {
        var bytes = Encoding.UTF8.GetBytes(text);
        if (bytes.Length < 1 || bytes.Length > MaxLength) return null;
        if (bytes.Any(b => !(b is >= 0x30 and <= 0x39) && b != 0x2E)) return null;
        if (bytes[0] == 0x2E || bytes[^1] == 0x2E) return null;
        for (var i = 1; i < bytes.Length; i++) if (bytes[i] == 0x2E && bytes[i - 1] == 0x2E) return null;
        return text;
    }

    /// <summary><c>vmin</c>: a whole number from 1 to <paramref name="newest"/>, else 1.</summary>
    public static int Oldest(int? value, int newest) => value is { } v && v >= 1 && v <= newest ? v : 1;
}

/// <summary>The hello a computer announces in its TXT record (§2). It is not proof of anything: the TLS handshake proves the key.</summary>
public sealed record SuperDropHello
{
    public const int MaxRecordBytes = 1300;
    public const string ServiceType = "_sxnearby._tcp";
    public const string Domain = "local.";
    public const int ProtocolVersion = 1;

    public int Version { get; init; } = ProtocolVersion;
    public SuperDropId Id { get; init; } = null!;
    public string Name { get; init; } = "";
    public SuperDropOS OS { get; init; }
    public string? Model { get; init; }
    public SuperDropWireVisibility Visibility { get; init; } = SuperDropWireVisibility.Everyone;
    /// <summary>The colour the person chose (one of <see cref="SuperDropIdenticon.HueNames"/>), or null.</summary>
    public string? Colour { get; init; }
    public string? AppVersion { get; init; }
    public int OldestVersion { get; init; } = 1;

    /// <summary>Makes a hello with <c>c</c>, <c>av</c> and <c>vmin</c> normalised the way a writer must.</summary>
    public static SuperDropHello Create(SuperDropId id, string name, SuperDropOS os, string? model = null, SuperDropWireVisibility visibility = SuperDropWireVisibility.Everyone,
        string? colour = null, string? appVersion = null, int oldestVersion = 1, int version = ProtocolVersion) => new()
    {
        Version = version,
        Id = id,
        Name = name,
        OS = os,
        Model = model,
        Visibility = visibility,
        Colour = colour is null ? null : SuperDropIdenticon.HueNameOf(colour),
        AppVersion = appVersion is null ? null : SuperDropAppVersion.Valid(appVersion),
        OldestVersion = SuperDropAppVersion.Oldest(oldestVersion, version),
    };

    /// <summary>The <c>key=value</c> entries in the rule book's order: v, id, n, os, md, av, vmin, c, vis.</summary>
    public IReadOnlyList<(string Key, byte[] Value)> Entries()
    {
        var list = new List<(string, byte[])>
        {
            ("v", Encoding.ASCII.GetBytes(Version.ToString(CultureInfo.InvariantCulture))),
            ("id", Encoding.ASCII.GetBytes(Id.Text)),
        };
        var everyone = Visibility == SuperDropWireVisibility.Everyone;
        if (everyone) list.Add(("n", Encoding.UTF8.GetBytes(SuperDropName.ForWire(Name))));
        list.Add(("os", Encoding.UTF8.GetBytes(OS.Token)));
        if (SuperDropName.Model(Model) is { } md) list.Add(("md", Encoding.ASCII.GetBytes(md)));
        if (everyone && AppVersion is { } av) list.Add(("av", Encoding.ASCII.GetBytes(av)));
        if (OldestVersion > 1) list.Add(("vmin", Encoding.ASCII.GetBytes(OldestVersion.ToString(CultureInfo.InvariantCulture))));
        if (everyone && Colour is { } c) list.Add(("c", Encoding.ASCII.GetBytes(c)));
        if (!everyone) list.Add(("vis", Encoding.ASCII.GetBytes("trusted")));
        return list;
    }

    /// <summary>The TXT record's wire form (RFC 6763 §6): each entry one length byte, then <c>key=value</c>.</summary>
    public byte[] ToTxt()
    {
        var bytes = new List<byte>();
        foreach (var (key, value) in Entries())
        {
            var entry = Encoding.ASCII.GetBytes(key + "=").Concat(value).ToArray();
            bytes.Add((byte)entry.Length);
            bytes.AddRange(entry);
        }
        return bytes.ToArray();
    }

    /// <summary>Keys lower-cased, the first of a key wins, empty entries and entries with a key outside 0x20…0x7E skipped; null when an entry runs past the end.</summary>
    public static Dictionary<string, byte[]>? ParseTxt(ReadOnlySpan<byte> data)
    {
        var result = new Dictionary<string, byte[]>();
        var at = 0;
        while (at < data.Length)
        {
            var length = data[at++];
            if (at + length > data.Length) return null;
            var entry = data.Slice(at, length);
            at += length;
            if (entry.Length == 0) continue;
            var split = entry.IndexOf((byte)'=');
            var keyBytes = split >= 0 ? entry[..split] : entry;
            if (keyBytes.Length == 0 || keyBytes.ToArray().Any(b => b < 0x20 || b > 0x7E)) continue;
            var key = SuperDropHelloText.AsciiLower(Encoding.ASCII.GetString(keyBytes));
            if (!result.ContainsKey(key)) result[key] = split >= 0 ? entry[(split + 1)..].ToArray() : [];
        }
        return result;
    }

    /// <summary>Reads a hello from TXT bytes (§2.3). Never throws.</summary>
    public static SuperDropHelloReading Decode(ReadOnlySpan<byte> txt)
    {
        static SuperDropHelloReading Fail(SuperDropHelloRejection r) => new(null, r);
        if (txt.Length > MaxRecordBytes) return Fail(SuperDropHelloRejection.Malformed);
        if (ParseTxt(txt) is not { } entries) return Fail(SuperDropHelloRejection.Malformed);
        if (!entries.TryGetValue("v", out var versionBytes) || !entries.TryGetValue("id", out var idBytes)) return Fail(SuperDropHelloRejection.NotSuperDrop);
        if (VersionNumber(versionBytes) is not { } version) return Fail(SuperDropHelloRejection.BadVersion);
        var idText = SuperDropHelloText.StrictUtf8(idBytes);
        if (idText is null || !SuperDropId.TryParse(idText, out var id)) return Fail(SuperDropHelloRejection.BadId);

        var name = entries.TryGetValue("n", out var n) ? SuperDropName.FromWire(n) : null;
        name ??= SuperDropName.Fallback(id);
        var osText = entries.TryGetValue("os", out var osb) ? SuperDropHelloText.StrictUtf8(osb) : null;
        var os = new SuperDropOS(osText is null ? "" : SuperDropHelloText.AsciiLower(osText));
        var model = entries.TryGetValue("md", out var md) ? (SuperDropHelloText.StrictUtf8(md) is { } t ? SuperDropName.Model(t) : null) : null;
        var visibility = entries.TryGetValue("vis", out var vis) && SuperDropHelloText.StrictUtf8(vis) is { } vt && SuperDropHelloText.AsciiLower(vt) == "trusted"
            ? SuperDropWireVisibility.TrustedOnly : SuperDropWireVisibility.Everyone;
        var everyone = visibility == SuperDropWireVisibility.Everyone;
        string? colour = null, appVersion = null;
        if (everyone)
        {
            if (entries.TryGetValue("c", out var cb) && SuperDropHelloText.StrictUtf8(cb) is { } ct) colour = SuperDropIdenticon.HueNameOf(ct);
            if (entries.TryGetValue("av", out var ab) && SuperDropHelloText.StrictUtf8(ab) is { } at) appVersion = SuperDropAppVersion.Valid(at);
        }
        var oldest = SuperDropAppVersion.Oldest(entries.TryGetValue("vmin", out var vm) ? VersionNumber(vm) : null, version);
        return new(new SuperDropHello
        {
            Version = version, Id = id, Name = name, OS = os, Model = model, Visibility = visibility,
            Colour = colour, AppVersion = appVersion, OldestVersion = oldest,
        }, null);
    }

    /// <summary>1 to 5 ASCII digits worth 1…65535.</summary>
    private static int? VersionNumber(byte[] bytes)
    {
        if (bytes.Length is < 1 or > 5 || bytes.Any(b => b < 0x30 || b > 0x39)) return null;
        var value = int.Parse(Encoding.ASCII.GetString(bytes), CultureInfo.InvariantCulture);
        return value is >= 1 and <= 65535 ? value : null;
    }

    public SuperDropDeviceKind DeviceKind => SuperDropDeviceKinds.Of(Model);
}

public enum SuperDropDeviceKind { Laptop, Desktop }

public static class SuperDropDeviceKinds
{
    public static SuperDropDeviceKind Of(string? model)
    {
        var lower = (model ?? "").ToLowerInvariant();
        return lower.StartsWith("macbook") || lower.StartsWith("laptop") || lower.StartsWith("notebook") ? SuperDropDeviceKind.Laptop : SuperDropDeviceKind.Desktop;
    }
}
