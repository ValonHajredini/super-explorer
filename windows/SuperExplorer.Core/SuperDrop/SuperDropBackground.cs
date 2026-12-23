using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace SuperExplorer.Core.SuperDrop;

// NB15 (rule book §22): the login helper keeps Bluetooth watch while the app is closed, so the map is ready the moment the app opens. Pure: no radio, no file
// system, no clock (the caller hands the time in). The file handling (owner-only, atomic) sits in the Shell.

/// <summary>§22.1–§22.2 and §22.6: does the helper use the radio now, how it listens, and the order it lets go.</summary>
public static class SuperDropBackgroundWatch
{
    /// <summary>The helper listens for this long, then sleeps until the next period: 2 s of 30 s is 6.7 % of the time (§22.2).</summary>
    public const double BurstSeconds = 2.0;
    public const double PeriodSeconds = 30.0;
    /// <summary>A cached computer seen this recently is drawn at once; an older one is grey with "last seen", or gone when nobody trusts it (§22.5).</summary>
    public const double FreshSeconds = 60.0;

    /// <summary>The helper uses the radio only when both switches are on, the app is not running (it has its own radio then) and the PC is awake.</summary>
    public static bool UsesRadio(bool backgroundSwitch, bool bluetoothSwitch, bool appRunning, bool asleep) =>
        backgroundSwitch && bluetoothSwitch && !appRunning && !asleep;

    public readonly record struct Plan(bool Advertise, bool Listen, double NextChange);

    /// <summary>The duty cycle; bursts run <c>[anchor + k·period, anchor + k·period + burst)</c>.</summary>
    public readonly record struct DutyCycle
    {
        public double Burst { get; }
        public double Period { get; }

        public DutyCycle() : this(BurstSeconds, PeriodSeconds) { }

        public DutyCycle(double burst, double period)
        {
            Period = Math.Max(period, 0.001);
            Burst = Math.Min(Math.Max(burst, 0.001), Period);
        }

        /// <summary>The e2e seam <c>SE_SUPERDROP_BT_DUTY_MS="200:1000"</c> (burst : period, milliseconds). Anything else is the real numbers.</summary>
        public static DutyCycle FromSeam(string? text)
        {
            var parts = (text ?? "").Split(':', StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length == 2 && double.TryParse(parts[0], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var b)
                && double.TryParse(parts[1], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var p) && b > 0 && p >= b && p <= 600_000)
                return new DutyCycle(b / 1000, p / 1000);
            return new DutyCycle();
        }

        /// <summary>Advertising is continuous while the radio is in use; listening is the burst.</summary>
        public Plan PlanAt(double now, double anchor)
        {
            var into = Math.Max(0, now - anchor);
            var k = Math.Floor(into / Period);
            var phase = into - k * Period;
            return phase < Burst ? new Plan(true, true, anchor + k * Period + Burst) : new Plan(true, false, anchor + (k + 1) * Period);
        }

        public double Share => Burst / Period;
    }

    public enum Step { StopAdvertising, StopScanning, ReleaseLock }

    /// <summary>The helper going quiet: radio first, then lock (§22.6).</summary>
    public static readonly IReadOnlyList<Step> GoingQuiet = [Step.StopAdvertising, Step.StopScanning, Step.ReleaseLock];
}

/// <summary>
/// §20.3.1 / §22.3: what the login helper is allowed to know of the Bluetooth keys. The helper never opens the signal key file: the app derives the 12-byte tokens
/// the keys will produce for the next three days and writes only those here. A leak lets someone follow those computers for at most three days.
/// </summary>
public sealed class SuperDropSignalWindow
{
    public const int CurrentVersion = 1;
    public const string FileName = "signal-window.json";
    /// <summary>From the epoch before now to 287 after it = 289 epochs, a little over three days.</summary>
    public const int EpochsBefore = 1;
    public const int EpochCount = 289;
    /// <summary>Own row + trusted rows.</summary>
    public const int MaxComputers = 64;
    public const int MaxBytes = 1_048_576;

    public enum Unusable { Missing, Damaged, WrongVersion, UsedUp, NotYet, WrongFile, NoOwnRow }

    public static string Words(Unusable u) => u switch
    {
        Unusable.Missing => "No Bluetooth window",
        Unusable.Damaged => "The Bluetooth window is damaged",
        Unusable.WrongVersion => "The Bluetooth window is from another version",
        Unusable.UsedUp => "The Bluetooth window is used up: open Super Explorer",
        Unusable.NotYet => "The Bluetooth window starts later than now",
        Unusable.WrongFile => "Not a Bluetooth window file",
        _ => "The Bluetooth window has no row for this computer",
    };

    /// <summary>The first epoch of every row.</summary>
    public ulong From { get; }
    public double Written { get; }
    /// <summary>This computer's tokens, one per epoch from <see cref="From"/>, 12 bytes each.</summary>
    public IReadOnlyList<byte[]> Own { get; }
    /// <summary>ID text to that computer's tokens.</summary>
    public IReadOnlyDictionary<string, IReadOnlyList<byte[]>> Computers { get; }

    public SuperDropSignalWindow(ulong from, double written, IReadOnlyList<byte[]> own, IReadOnlyDictionary<string, IReadOnlyList<byte[]>> computers)
    {
        From = from; Written = written; Own = own; Computers = computers;
    }

    /// <summary>Derived tokens for the horizon. <paramref name="held"/> may hold more IDs than <paramref name="trusted"/>: only trusted ones get a row (at most 63, the first by ID text). Nothing of the keys is kept.</summary>
    public static SuperDropSignalWindow Make(byte[] ownKey, IReadOnlyDictionary<string, byte[]> held, IReadOnlySet<string> trusted, double now)
    {
        var nowEpoch = SuperDropSignal.Epoch(now);
        var first = nowEpoch >= EpochsBefore ? nowEpoch - EpochsBefore : 0;
        List<byte[]> Row(byte[] key) => Enumerable.Range(0, EpochCount).Select(i => SuperDropSignal.Token(key, first + (ulong)i)[..SuperDropSignal.AdvertisedTokenBytes]).ToList();
        var computers = new SortedDictionary<string, IReadOnlyList<byte[]>>(StringComparer.Ordinal);
        foreach (var id in trusted.OrderBy(x => x, StringComparer.Ordinal))
        {
            if (computers.Count >= MaxComputers - 1) break;
            if (!held.TryGetValue(id, out var key) || !SuperDropId.TryParse(id, out _)) continue;
            computers[id] = Row(key);
        }
        return new SuperDropSignalWindow(first, now, Row(ownKey), computers);
    }

    private int? Index(double unix, int offset)
    {
        var epoch = (long)SuperDropSignal.Epoch(unix) + offset;
        var i = epoch - (long)From;
        return i >= 0 && i < EpochCount ? (int)i : null;
    }

    /// <summary>Whether the window covers <paramref name="unix"/>: null when it does.</summary>
    public Unusable? StateAt(double unix)
    {
        var epoch = (long)SuperDropSignal.Epoch(unix);
        if (epoch < (long)From + EpochsBefore - 1) return Unusable.NotYet;
        if (epoch > (long)From + EpochCount - 1) return Unusable.UsedUp;
        return null;
    }

    /// <summary>The 16 bytes this computer advertises now (magic + token); null when the window does not cover now.</summary>
    public byte[]? Advertisement(double unix)
    {
        if (StateAt(unix) is not null || Index(unix, 0) is not { } i || i >= Own.Count) return null;
        return SuperDropRadioBytes.Join(SuperDropSignal.Magic, Own[i]);
    }

    /// <summary>This computer's own 12-byte tokens (hex) for the epoch before, this one and the next: what an envelope's recipient is compared with.</summary>
    public IReadOnlySet<string> OwnTokens(double unix)
    {
        var set = new HashSet<string>();
        for (var offset = -1; offset <= 1; offset++)
            if (Index(unix, offset) is { } i && i < Own.Count) set.Add(SuperDropRadioBytes.Hex(Own[i]));
        return set;
    }

    /// <summary>The trusted computer whose token for the epoch before, this one or the next is <paramref name="heard"/>, else null (a stranger: the caller counts it and drops it).</summary>
    public string? Resolve(double unix, ReadOnlySpan<byte> heard)
    {
        if (!SuperDropSignal.IsSignal(heard) || StateAt(unix) is not null) return null;
        var token = heard[^SuperDropSignal.AdvertisedTokenBytes..];
        string? found = null;
        foreach (var (id, tokens) in Computers)
            for (var offset = -1; offset <= 1; offset++)
                if (Index(unix, offset) is { } i && i < tokens.Count && SuperDropRadioBytes.EqualInConstantTime(tokens[i], token)) found = id;
        return found;
    }

    // the file

    private sealed class Wire
    {
        [JsonPropertyName("version")] public int Version { get; set; }
        [JsonPropertyName("written")] public double Written { get; set; }
        [JsonPropertyName("from")] public ulong From { get; set; }
        [JsonPropertyName("own")] public string Own { get; set; } = "";
        [JsonPropertyName("computers")] public Dictionary<string, string> Computers { get; set; } = new();
    }

    private static string Pack(IReadOnlyList<byte[]> tokens) => SuperDropRadioBytes.Hex(SuperDropRadioBytes.Join(tokens.ToArray()));

    private static List<byte[]>? Unpack(string? text)
    {
        var bytes = SuperDropRadioBytes.FromHex(text);
        if (bytes is null || bytes.Length != EpochCount * SuperDropSignal.AdvertisedTokenBytes) return null;
        return Enumerable.Range(0, EpochCount).Select(i => bytes[(i * SuperDropSignal.AdvertisedTokenBytes)..((i + 1) * SuperDropSignal.AdvertisedTokenBytes)]).ToList();
    }

    public byte[] Encode()
    {
        var wire = new Wire { Version = CurrentVersion, Written = Written, From = From, Own = Pack(Own), Computers = Computers.ToDictionary(p => p.Key, p => Pack(p.Value)) };
        return JsonSerializer.SerializeToUtf8Bytes(wire);
    }

    public abstract record ReadResult
    {
        public sealed record Window(SuperDropSignalWindow Value) : ReadResult;
        public sealed record Bad(Unusable Why) : ReadResult;
    }

    /// <summary>
    /// The only thing the helper reads for Bluetooth. Damage, another version, a file over the limit or no own row is "no Bluetooth"; a row of the wrong length is dropped
    /// (that computer is not resolved). Whether the file is a link or somebody else's is the caller's check (the Shell).
    /// </summary>
    public static ReadResult Parse(byte[]? data)
    {
        if (data is null) return new ReadResult.Bad(Unusable.Missing);
        if (data.Length > MaxBytes) return new ReadResult.Bad(Unusable.Damaged);
        Wire? wire;
        try { wire = JsonSerializer.Deserialize<Wire>(data); }
        catch (JsonException) { return new ReadResult.Bad(Unusable.Damaged); }
        if (wire is null) return new ReadResult.Bad(Unusable.Damaged);
        if (wire.Version != CurrentVersion) return new ReadResult.Bad(Unusable.WrongVersion);
        if (Unpack(wire.Own) is not { } own) return new ReadResult.Bad(Unusable.NoOwnRow);
        var rows = new SortedDictionary<string, IReadOnlyList<byte[]>>(StringComparer.Ordinal);
        foreach (var (id, text) in wire.Computers.OrderBy(p => p.Key, StringComparer.Ordinal))
        {
            if (rows.Count >= MaxComputers - 1) break;
            if (!SuperDropId.TryParse(id, out _) || Unpack(text) is not { } tokens) continue;
            rows[id] = tokens;
        }
        return new ReadResult.Window(new SuperDropSignalWindow(wire.From, wire.Written, own, rows));
    }
}

public enum SuperDropCachedDrawing { Live, Grey, Gone }

public enum SuperDropCacheSource { Network, Bluetooth }

/// <summary>One computer the helper saw (§22.4). IDs are ID text; <see cref="Seen"/> is unix seconds.</summary>
public sealed record SuperDropHelperCacheEntry(
    string Id, string Name, string Os, string? Model, string? Colour, SuperDropCacheSource Source, double Seen, string? Road, double? Metres, int Samples, bool Trusted);

/// <summary>§22.4: what the login helper saw while the app was closed. Never a stranger; a cached computer is only drawn, never sent to.</summary>
public sealed class SuperDropHelperCache
{
    public const int CurrentVersion = 1;
    public const int MaxEntries = 64;
    public const int MaxBytes = 64 * 1024;
    public const string FileName = "helper-cache.json";
    public const int MaxName = 80;
    public const int MaxModel = 31;

    public double Written { get; init; }
    public IReadOnlyList<SuperDropHelperCacheEntry> Entries { get; init; } = [];
    /// <summary>Why the helper has no Bluetooth (a <see cref="SuperDropSignalWindow.Unusable"/> name), else null.</summary>
    public string? NoBluetooth { get; init; }

    private static readonly HashSet<string> Roads = ["cable", "wifi", "other"];

    /// <summary>The rule of §22.5.</summary>
    public static SuperDropCachedDrawing Drawing(SuperDropHelperCacheEntry entry, double now) =>
        now - entry.Seen <= SuperDropBackgroundWatch.FreshSeconds ? SuperDropCachedDrawing.Live : entry.Trusted ? SuperDropCachedDrawing.Grey : SuperDropCachedDrawing.Gone;

    private static bool IsRealTime(double t, double now) => double.IsFinite(t) && t > 946_684_800 && t < now + 86_400;

    /// <summary>A name as one plain line: no control or direction-overriding character, cut by UTF-8 bytes (the rule-book name cleaner belongs to the wire lane).</summary>
    internal static string Clean(string text, int limit)
    {
        var sb = new StringBuilder();
        var bytes = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            var v = rune.Value;
            if (v < 0x20 || (v >= 0x7f && v < 0xa0) || (v >= 0x200b && v <= 0x200f) || (v >= 0x202a && v <= 0x202e) || (v >= 0x2066 && v <= 0x2069) || v == 0xfeff) continue;
            var size = rune.Utf8SequenceLength;
            if (bytes + size > limit) break;
            sb.Append(rune.ToString());
            bytes += size;
        }
        return sb.ToString().Trim();
    }

    private static string Token(string text)
    {
        var kept = new string(text.ToLowerInvariant().Where(c => c < 128 && char.IsLetterOrDigit(c)).Take(16).ToArray());
        return kept.Length == 0 ? "other" : kept;
    }

    private static string? Letters(string? text)
    {
        var kept = new string((text ?? "").Where(c => c < 128 && char.IsLetter(c)).Take(16).ToArray()).ToLowerInvariant();
        return kept.Length == 0 ? null : kept;
    }

    /// <summary>Cut to the limits: valid IDs only, one entry per ID (the newest), clean strings, a sane clock, at most 64 entries (the most recently seen) that fit 64 KiB.</summary>
    public SuperDropHelperCache Normalized(double now)
    {
        var newest = new Dictionary<string, SuperDropHelperCacheEntry>();
        foreach (var raw in Entries)
        {
            if (!SuperDropId.TryParse(raw.Id, out _) || !IsRealTime(raw.Seen, now)) continue;
            var metres = raw.Metres is { } m && double.IsFinite(m) && m >= 0 && m <= SuperDropRanging.MaxDistance * 2 ? m : (double?)null;
            var model = Clean(raw.Model ?? "", MaxModel);
            var entry = raw with
            {
                Name = Clean(raw.Name, MaxName),
                Model = model.Length == 0 ? null : model,
                Os = Token(raw.Os),
                Colour = Letters(raw.Colour),
                Road = raw.Road is { } r && Roads.Contains(r) ? r : null,
                Metres = metres,
                Samples = metres is null ? 0 : Math.Clamp(raw.Samples, 0, 1_000_000),
            };
            if (newest.TryGetValue(entry.Id, out var known) && known.Seen >= entry.Seen) continue;
            newest[entry.Id] = entry;
        }
        var kept = newest.Values.OrderByDescending(e => e.Seen).ThenBy(e => e.Id, StringComparer.Ordinal).Take(MaxEntries).ToList();
        var result = new SuperDropHelperCache
        {
            Written = now, Entries = kept, NoBluetooth = NoBluetooth is null ? null : new string(NoBluetooth.Where(char.IsLetter).Take(24).ToArray()),
        };
        while (result.Entries.Count > 0 && result.Encode().Length > MaxBytes) result = new SuperDropHelperCache { Written = now, Entries = result.Entries.Take(result.Entries.Count - 1).ToList(), NoBluetooth = result.NoBluetooth };
        return result;
    }

    private sealed class WireEntry
    {
        [JsonPropertyName("id")] public string? Id { get; set; }
        [JsonPropertyName("name")] public string? Name { get; set; }
        [JsonPropertyName("os")] public string? Os { get; set; }
        [JsonPropertyName("model")] public string? Model { get; set; }
        [JsonPropertyName("colour")] public string? Colour { get; set; }
        [JsonPropertyName("source")] public string? Source { get; set; }
        [JsonPropertyName("seen")] public double Seen { get; set; }
        [JsonPropertyName("road")] public string? Road { get; set; }
        [JsonPropertyName("metres")] public double? Metres { get; set; }
        [JsonPropertyName("samples")] public int Samples { get; set; }
        [JsonPropertyName("trusted")] public bool Trusted { get; set; }
    }

    private sealed class Wire
    {
        [JsonPropertyName("version")] public int Version { get; set; }
        [JsonPropertyName("written")] public double Written { get; set; }
        [JsonPropertyName("noBluetooth")] public string? NoBluetooth { get; set; }
        [JsonPropertyName("entries")] public List<JsonElement> Entries { get; set; } = [];
    }

    public byte[] Encode()
    {
        var wire = new
        {
            version = CurrentVersion,
            written = Written,
            noBluetooth = NoBluetooth,
            entries = Entries.Select(e => new WireEntry
            {
                Id = e.Id, Name = e.Name, Os = e.Os, Model = e.Model, Colour = e.Colour, Source = e.Source == SuperDropCacheSource.Network ? "network" : "bluetooth",
                Seen = e.Seen, Road = e.Road, Metres = e.Metres, Samples = e.Samples, Trusted = e.Trusted,
            }).ToList(),
        };
        return JsonSerializer.SerializeToUtf8Bytes(wire, new JsonSerializerOptions { DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull });
    }

    /// <summary>Read what is there. A damaged file, another version or a file over the limit is nothing; a damaged entry does not cost the others.</summary>
    public static SuperDropHelperCache Parse(byte[]? data, double now)
    {
        var empty = new SuperDropHelperCache();
        if (data is null || data.Length > MaxBytes + 1024) return empty;
        Wire? wire;
        try { wire = JsonSerializer.Deserialize<Wire>(data); }
        catch (JsonException) { return empty; }
        if (wire is null || wire.Version != CurrentVersion) return empty;
        var found = new List<SuperDropHelperCacheEntry>();
        foreach (var element in wire.Entries.Take(MaxEntries * 4))
        {
            WireEntry? e;
            try { e = element.Deserialize<WireEntry>(); }
            catch (JsonException) { continue; }
            if (e?.Id is null || e.Name is null || e.Os is null) continue;
            found.Add(new SuperDropHelperCacheEntry(
                e.Id, e.Name, e.Os, e.Model, e.Colour, e.Source == "network" ? SuperDropCacheSource.Network : SuperDropCacheSource.Bluetooth, e.Seen, e.Road, e.Metres, e.Samples, e.Trusted));
        }
        return new SuperDropHelperCache { Written = wire.Written, Entries = found, NoBluetooth = wire.NoBluetooth }.Normalized(now);
    }
}

/// <summary>§22.5: what the app does with the helper's cache.</summary>
public sealed record SuperDropCachePlan(IReadOnlyList<SuperDropHelperCacheEntry> Live, IReadOnlyList<SuperDropHelperCacheEntry> Grey)
{
    public static SuperDropCachePlan Make(
        SuperDropHelperCache cache, string me, Func<string, bool> isTrusted, Func<string, bool> isBlocked, double now, bool discoveryConfirmed)
    {
        var live = new List<SuperDropHelperCacheEntry>();
        var grey = new List<SuperDropHelperCacheEntry>();
        foreach (var entry in cache.Entries)
        {
            if (entry.Id == me || !SuperDropId.TryParse(entry.Id, out _)) continue;
            if (!isTrusted(entry.Id) || isBlocked(entry.Id)) continue;
            switch (SuperDropHelperCache.Drawing(entry, now))
            {
                case SuperDropCachedDrawing.Live: (discoveryConfirmed ? grey : live).Add(entry); break;
                case SuperDropCachedDrawing.Grey: grey.Add(entry); break;
            }
        }
        return new SuperDropCachePlan(live, grey);
    }
}
