using System.Text;
using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>One line of a <c>near</c> message: "from here I measured the computer <c>Id</c> at <c>Metres</c>, from <c>Samples</c> samples" (§20.4.3).</summary>
public sealed record SuperDropNearEntry(string Id, double Metres, int Samples)
{
    public const int MaxEntries = 64;
    public const int MaxBytes = 8 * 1024;
}

/// <summary>§20.4.3: a <c>near</c> is taken only if it is exactly as said. The wire lane owns the JSON frame; these are the content rules.</summary>
public static class SuperDropNearRules
{
    /// <summary>A JSON number that is a whole number (not a boolean, not 1.5; 3.0 is read as 3).</summary>
    public static long? IntegerOf(JsonElement value)
    {
        if (value.ValueKind != JsonValueKind.Number) return null;
        if (!value.TryGetDouble(out var d) || double.IsNaN(d) || d != Math.Floor(d) || Math.Abs(d) > 9_007_199_254_740_992) return null;
        return (long)d;
    }

    /// <summary>The epoch and the entries of a valid <c>near</c>; null for a message that is malformed (a bad id, a distance outside 0.1…40.0, a count outside 1…65535, a repeated id, more than 64 entries, more than 8 KiB).</summary>
    public static (ulong Epoch, IReadOnlyList<SuperDropNearEntry> Entries)? Parse(JsonElement message, int sizeBytes)
    {
        if (sizeBytes > SuperDropNearEntry.MaxBytes || message.ValueKind != JsonValueKind.Object) return null;
        if (!message.TryGetProperty("e", out var e) || IntegerOf(e) is not { } epoch || epoch < 0) return null;
        if (!message.TryGetProperty("l", out var l) || l.ValueKind != JsonValueKind.Array || l.GetArrayLength() > SuperDropNearEntry.MaxEntries) return null;
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var entries = new List<SuperDropNearEntry>();
        foreach (var item in l.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.Object) return null;
            if (!item.TryGetProperty("id", out var id) || id.ValueKind != JsonValueKind.String || id.GetString() is not { } text
                || Encoding.UTF8.GetByteCount(text) != 35 || !seen.Add(text)) return null;
            if (!item.TryGetProperty("d", out var d) || d.ValueKind != JsonValueKind.Number || !d.TryGetDouble(out var metres) || !(metres >= 0.1 && metres <= 40.0)) return null;
            if (!item.TryGetProperty("n", out var n) || IntegerOf(n) is not { } count || count < 1 || count > 65535) return null;
            entries.Add(new SuperDropNearEntry(text, metres, (int)count));
        }
        return ((ulong)epoch, entries);
    }

    /// <summary>The bytes of a <c>near</c> (one decimal for the distance).</summary>
    public static byte[] Encode(ulong epoch, IReadOnlyList<SuperDropNearEntry> entries)
    {
        var rows = entries.Select(x => $"{{\"id\":\"{x.Id}\",\"d\":{x.Metres.ToString("0.0", System.Globalization.CultureInfo.InvariantCulture)},\"n\":{x.Samples}}}");
        return Encoding.UTF8.GetBytes($"{{\"t\":\"near\",\"e\":{epoch},\"l\":[{string.Join(',', rows)}]}}");
    }

    /// <summary>§20.4.3: what a computer may name in a <c>near</c> it sends to <paramref name="receiver"/>: the receiver itself and the computers that say everyone; never a stranger or a trusted-only computer.</summary>
    public static bool MayName(string subject, string receiver, bool subjectSaysEveryone) => subject == receiver || subjectSaysEveryone;
}
