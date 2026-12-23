using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>The limits of Mac data and the one deny list (rule book §12.4 and §12.5). Every number is checked BEFORE a byte is written.</summary>
public static class SuperDropMacRules
{
    public const int MaxAttributes = 64;
    public const int MaxBigAttributes = 16;
    public const int MaxNameBytes = 127;
    public const int MaxInlineValue = 2048;
    public const int MaxInlineTotal = 16 * 1024;
    public const long MaxBigValue = 64L * 1024 * 1024;
    public const long MaxBigPerEntry = 128L * 1024 * 1024;
    public const long MaxBigPerTransfer = 1024L * 1024 * 1024;
    public const long MaxInlinePerTransfer = 64L * 1024 * 1024;
    public const int MaxMacNameBytes = 255;

    /// <summary>The name of the stream a Windows receiver keeps what it did not apply in (§12.9).</summary>
    public const string StreamName = "superdrop.mac";

    /// <summary>A name the receiver may ever hold: UTF-8, 1 … 127 bytes, no control character (NUL included).</summary>
    public static bool IsValidName(string name)
    {
        if (name.Length == 0) return false;
        int bytes;
        try { bytes = Strict.GetByteCount(name); } catch (EncoderFallbackException) { return false; }
        if (bytes is < 1 or > MaxNameBytes) return false;
        return !HasControl(name);
    }

    internal static readonly UTF8Encoding Strict = new(false, true);

    internal static bool HasControl(string text)
    {
        foreach (var c in text) if (c < 0x20 || (c >= 0x7F && c <= 0x9F)) return true;
        return false;
    }

    private static readonly HashSet<string> DeniedNames = new(StringComparer.Ordinal)
    {
        "com.apple.quarantine", "com.apple.provenance", "com.apple.macl", "com.apple.rootless", "com.apple.lastuseddate#ps",
        "com.apple.metadata:kmditemwherefroms", "com.apple.metadata:kmditemdownloadeddate", "com.apple.metadata:kmditemresumablecopy",
        "com.apple.application-instance", "app.superexplorer.superdrop.mac",
    };

    private static readonly string[] DeniedPrefixes =
    [
        "com.apple.system.", "com.apple.finder.copy.", "com.apple.metadata:kmdlabel_", "com.apple.fileprovider.", "com.apple.diskimages.", "com.apple.appstore.",
    ];

    /// <summary>A name that is never sent and never applied (§12.5). The comparison ignores case (ASCII, as the names are).</summary>
    public static bool IsDenied(string name)
    {
        var lower = name.ToLowerInvariant();
        if (DeniedNames.Contains(lower)) return true;
        foreach (var prefix in DeniedPrefixes) if (lower.StartsWith(prefix, StringComparison.Ordinal)) return true;
        return false;
    }

    /// <summary>Names and values of the small attributes (what a list entry weighs).</summary>
    public static int InlineBytes(SuperDropMacData mac)
    {
        var total = 0;
        foreach (var (name, value) in mac.Small) total += Strict.GetByteCount(name) + value.Length;
        return total;
    }

    public static long BigBytes(SuperDropMacData mac) => mac.Big.Sum(b => b.Size);

    /// <summary>
    /// The mode a Mac receiver gives an item (§12.7): the sent bits cut to owner rwx and group / other r-x, the owner keeps read and write (a folder: all three);
    /// none sent = 0644 / 0755. A Windows receiver does not apply it; the vectors of <c>macdata.json</c> prove it.
    /// </summary>
    public static int SafeMode(int? sent, bool isFolder)
    {
        if (sent is null) return isFolder ? 0x1ED : 0x1A4;
        return (sent.Value & 0x1ED) | (isFolder ? 0x1C0 : 0x180);
    }

    /// <summary>Does a Windows computer keep Mac data beside the item (§12.9)? Only when there is something it cannot hold itself.</summary>
    public static bool NeedsStream(SuperDropMacData? mac, string? link)
    {
        if (link is not null) return true;
        return mac is not null && (mac.Small.Count > 0 || mac.Big.Count > 0 || mac.Mode is not null || mac.TrueName is not null);
    }
}

/// <summary>The order of two names by their UTF-8 bytes (which is the order of their code points).</summary>
public sealed class SuperDropUtf8Order : IComparer<string>
{
    public static readonly SuperDropUtf8Order Instance = new();

    public int Compare(string? x, string? y)
    {
        if (ReferenceEquals(x, y)) return 0;
        if (x is null) return -1;
        if (y is null) return 1;
        var a = x.EnumerateRunes().GetEnumerator();
        var b = y.EnumerateRunes().GetEnumerator();
        while (true)
        {
            var more1 = a.MoveNext();
            var more2 = b.MoveNext();
            if (!more1 || !more2) return more1 == more2 ? 0 : more1 ? 1 : -1;
            var d = a.Current.Value.CompareTo(b.Current.Value);
            if (d != 0) return d;
        }
    }
}

/// <summary><c>m</c> as JSON text, and back (§12.2).</summary>
public static class SuperDropMacCodec
{
    /// <summary>The JSON object of <paramref name="mac"/>, members in a fixed order (c t o f a x n); small attributes sorted by name.</summary>
    public static string Json(SuperDropMacData mac)
    {
        var fields = new List<string>();
        if (mac.Created is { } c) fields.Add("\"c\":" + c);
        if (mac.Modified is { } t) fields.Add("\"t\":" + t);
        if (mac.Mode is { } o) fields.Add("\"o\":" + o);
        if (mac.Flags != 0) fields.Add("\"f\":" + mac.Flags);
        if (mac.Small.Count > 0)
        {
            var rows = mac.Small.OrderBy(p => p.Key, SuperDropUtf8Order.Instance)
                .Select(p => SuperDropJson.Quote(p.Key) + ":\"" + Convert.ToBase64String(p.Value) + "\"");
            fields.Add("\"a\":{" + string.Join(',', rows) + "}");
        }
        if (mac.Big.Count > 0)
            fields.Add("\"x\":[" + string.Join(',', mac.Big.Select(b => "{\"n\":" + SuperDropJson.Quote(b.Name) + ",\"s\":" + b.Size + "}")) + "]");
        if (mac.TrueName is { } n) fields.Add("\"n\":" + SuperDropJson.Quote(n));
        return "{" + string.Join(',', fields) + "}";
    }

    /// <summary>Reads the <c>m</c> member of an entry; null = invalid (the whole list is refused). An unknown member is ignored; a folder or a link has no big attributes.</summary>
    public static SuperDropMacData? Decode(SuperDropJsonNode? node, bool isFolder, bool isLink)
    {
        if (node is not SuperDropJsonObject obj) return null;
        if (!Integer(obj, "c", 0, SuperDropJsonNumber.MaxInteger, out var created)) return null;
        if (!Integer(obj, "t", 0, SuperDropJsonNumber.MaxInteger, out var modified)) return null;
        if (!Integer(obj, "o", 0, 0xFFF, out var mode)) return null;
        if (!Integer(obj, "f", 0, SuperDropJsonNumber.MaxInteger, out var flags)) return null;
        var small = new Dictionary<string, byte[]>(StringComparer.Ordinal);
        var names = new HashSet<string>(StringComparer.Ordinal);
        if (obj.Get("a") is { } smallNode)
        {
            if (smallNode is not SuperDropJsonObject table || table.Count > SuperDropMacRules.MaxAttributes) return null;
            var total = 0;
            var sorted = new List<(string, byte[])>();
            foreach (var (name, value) in table.Members)
            {
                if (!SuperDropMacRules.IsValidName(name) || value is not SuperDropJsonString text) return null;
                if (text.Value.Length > (SuperDropMacRules.MaxInlineValue + 2) / 3 * 4) return null;
                if (!StrictBase64(text.Value, out var bytes) || bytes.Length > SuperDropMacRules.MaxInlineValue) return null;
                total += SuperDropMacRules.Strict.GetByteCount(name) + bytes.Length;
                if (total > SuperDropMacRules.MaxInlineTotal) return null;
                names.Add(name);
                sorted.Add((name, bytes));
            }
            foreach (var (name, bytes) in sorted.OrderBy(p => p.Item1, SuperDropUtf8Order.Instance)) small[name] = bytes;
        }
        var big = new List<SuperDropBigAttribute>();
        if (obj.Get("x") is { } bigNode)
        {
            if (isFolder || isLink || bigNode is not SuperDropJsonArray rows) return null;
            if (rows.Items.Count > SuperDropMacRules.MaxBigAttributes || rows.Items.Count + small.Count > SuperDropMacRules.MaxAttributes) return null;
            long total = 0;
            foreach (var item in rows.Items)
            {
                if (item is not SuperDropJsonObject row) return null;
                if (row.Get("n") is not SuperDropJsonString name || !SuperDropMacRules.IsValidName(name.Value)) return null;
                if (row.Get("s") is not SuperDropJsonNumber sizeNode || !sizeNode.TryGetInteger(out var size)
                    || size < 1 || size > SuperDropMacRules.MaxBigValue || !names.Add(name.Value)) return null;
                total += size;
                if (total > SuperDropMacRules.MaxBigPerEntry) return null;
                big.Add(new SuperDropBigAttribute(name.Value, size));
            }
        }
        string? trueName = null;
        if (obj.Get("n") is { } nameNode)
        {
            if (nameNode is not SuperDropJsonString text || !IsValidMacName(text.Value)) return null;
            trueName = text.Value;
        }
        return new SuperDropMacData
        {
            Created = created, Modified = modified, Mode = mode is { } m ? (int)m : null, Flags = (int)((flags ?? 0) & (SuperDropMacData.Hidden | SuperDropMacData.Locked)),
            Small = small, Big = big, TrueName = trueName,
        };
    }

    private static bool Integer(SuperDropJsonObject obj, string key, long min, long max, out long? value)
    {
        value = null;
        if (obj.Get(key) is not { } node) return true;
        if (node is not SuperDropJsonNumber number || !number.TryGetInteger(out var v) || v < min || v > max) return false;
        value = v;
        return true;
    }

    /// <summary>Base64 with the alphabet and the padding the standard says, and nothing else (no white space, no missing padding).</summary>
    internal static bool StrictBase64(string text, out byte[] bytes)
    {
        bytes = [];
        if (text.Length % 4 != 0) return false;
        for (var i = 0; i < text.Length; i++)
        {
            var c = text[i];
            var good = c is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or >= '0' and <= '9' or '+' or '/' || (c == '=' && i >= text.Length - 2);
            if (!good) return false;
        }
        if (text.Length >= 2 && text[^2] == '=' && text[^1] != '=') return false;
        try { bytes = Convert.FromBase64String(text); return true; }
        catch (FormatException) { return false; }
    }

    /// <summary>The true name of a component (§12.6): one name, no '/', no NUL, not "." or "..", at most 255 bytes.</summary>
    public static bool IsValidMacName(string name)
    {
        if (name.Length == 0 || name is "." or "..") return false;
        int bytes;
        try { bytes = SuperDropMacRules.Strict.GetByteCount(name); } catch (EncoderFallbackException) { return false; }
        if (bytes > SuperDropMacRules.MaxMacNameBytes) return false;
        return !name.Contains('/') && !name.Contains('\0');
    }

    /// <summary>A name with each control character replaced by '_' (the form the path carries, §12.6).</summary>
    public static string Substituted(string name)
    {
        if (!SuperDropMacRules.HasControl(name)) return name;
        var sb = new StringBuilder(name.Length);
        foreach (var c in name) sb.Append(c < 0x20 || (c >= 0x7F && c <= 0x9F) ? '_' : c);
        return sb.ToString();
    }
}
