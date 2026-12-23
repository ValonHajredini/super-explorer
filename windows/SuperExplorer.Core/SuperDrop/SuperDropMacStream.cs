using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// The Mac data a Windows computer keeps unchanged in an NTFS alternate data stream named <c>superdrop.mac</c> and sends back as it came (§12.9).
/// The document is <c>{"v":1,"c","t","o","f","a":{name:base64},"l","n"}</c> in UTF-8, members only when there is something to say.
/// </summary>
public sealed record SuperDropMacStream(SuperDropMacData Mac, IReadOnlyDictionary<string, byte[]> Values, string? Link)
{
    public const string Name = SuperDropMacRules.StreamName;
    public const int MaxBytes = 400 * 1024 * 1024;

    public byte[] Encode()
    {
        var fields = new List<string> { "\"v\":1" };
        if (Mac.Created is { } c) fields.Add("\"c\":" + c);
        if (Mac.Modified is { } t) fields.Add("\"t\":" + t);
        if (Mac.Mode is { } o) fields.Add("\"o\":" + o);
        if (Mac.Flags != 0) fields.Add("\"f\":" + Mac.Flags);
        if (Values.Count > 0)
        {
            var rows = Values.OrderBy(p => p.Key, SuperDropUtf8Order.Instance).Select(p => SuperDropJson.Quote(p.Key) + ":\"" + Convert.ToBase64String(p.Value) + "\"");
            fields.Add("\"a\":{" + string.Join(',', rows) + "}");
        }
        if (Link is { } l) fields.Add("\"l\":" + SuperDropJson.Quote(l));
        if (Mac.TrueName is { } n) fields.Add("\"n\":" + SuperDropJson.Quote(n));
        return Encoding.UTF8.GetBytes("{" + string.Join(',', fields) + "}");
    }

    /// <summary>Reads a stream back; null when it is not one of ours (it is then ignored). A value over the inline limit becomes a big attribute again; a bad name or a value that is not base64 is skipped.</summary>
    public static SuperDropMacStream? Decode(ReadOnlySpan<byte> data)
    {
        if (data.Length > MaxBytes) return null;
        SuperDropJsonNode node;
        try { node = SuperDropJson.Parse(data); } catch (SuperDropJsonException) { return null; }
        if (node is not SuperDropJsonObject o) return null;
        if (o.Get("v") is not SuperDropJsonNumber v || !v.TryGetInteger(out var version) || version != 1) return null;
        long? Int(string key) => o.Get(key) is SuperDropJsonNumber n && n.TryGetInteger(out var x) ? x : null;
        var small = new Dictionary<string, byte[]>(StringComparer.Ordinal);
        var big = new List<SuperDropBigAttribute>();
        var values = new Dictionary<string, byte[]>(StringComparer.Ordinal);
        if (o.Get("a") is SuperDropJsonObject table)
        {
            foreach (var (name, raw) in table.Members.OrderBy(p => p.Key, SuperDropUtf8Order.Instance))
            {
                if (!SuperDropMacRules.IsValidName(name) || raw is not SuperDropJsonString text || !SuperDropMacCodec.StrictBase64(text.Value, out var bytes)) continue;
                values[name] = bytes;
                if (bytes.Length <= SuperDropMacRules.MaxInlineValue) small[name] = bytes;
                else big.Add(new SuperDropBigAttribute(name, bytes.Length));
            }
        }
        string? trueName = o.Get("n") is SuperDropJsonString nm && SuperDropMacCodec.IsValidMacName(nm.Value) ? nm.Value : null;
        var mac = new SuperDropMacData
        {
            Created = Int("c"), Modified = Int("t"), Mode = Int("o") is { } mode ? (int)mode : null,
            Flags = (int)((Int("f") ?? 0) & (SuperDropMacData.Hidden | SuperDropMacData.Locked)), Small = small, Big = big, TrueName = trueName,
        };
        return new SuperDropMacStream(mac, values, o.Get("l") is SuperDropJsonString link ? link.Value : null);
    }
}
