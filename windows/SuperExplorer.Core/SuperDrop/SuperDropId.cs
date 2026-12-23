using System.Diagnostics.CodeAnalysis;
using System.Security.Cryptography;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>A computer's identity (rule book §3): the first 20 bytes of SHA-256 of its P-256 public key (X9.63, 65 bytes).</summary>
public sealed class SuperDropId : IEquatable<SuperDropId>, IComparable<SuperDropId>
{
    public const int ByteCount = 20;
    private const string Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    private const string InstancePrefix = "SD-";
    private readonly byte[] _bytes;

    private SuperDropId(byte[] bytes)
    {
        _bytes = bytes;
        Compact = Encode(bytes);
        Text = string.Join('-', Enumerable.Range(0, 4).Select(i => Compact.Substring(i * 8, 8)));
    }

    public ReadOnlySpan<byte> Bytes => _bytes;
    /// <summary>32 base32 characters, upper case, no padding.</summary>
    public string Compact { get; }
    /// <summary>The canonical text: four groups of eight joined by '-'.</summary>
    public string Text { get; }
    /// <summary>The first group; for people to compare, never for a program to trust.</summary>
    public string Short => Compact[..8];
    /// <summary>The DNS-SD instance name (§1.3).</summary>
    public string InstanceName => InstancePrefix + Compact;

    public static SuperDropId FromBytes(ReadOnlySpan<byte> bytes) =>
        bytes.Length == ByteCount ? new SuperDropId(bytes.ToArray()) : throw new ArgumentException("An ID has 20 bytes.", nameof(bytes));

    /// <summary>The ID of a public key (0x04 ‖ X ‖ Y); null for anything that is not a point of P-256.</summary>
    public static SuperDropId? FromPublicKey(ReadOnlySpan<byte> x963)
    {
        if (x963.Length != 65 || x963[0] != 4) return null;
        try
        {
            using var key = ECDsa.Create(new ECParameters
            {
                Curve = ECCurve.NamedCurves.nistP256,
                Q = new ECPoint { X = x963.Slice(1, 32).ToArray(), Y = x963.Slice(33, 32).ToArray() },
            }); // refuses a point that is not on the curve
        }
        catch (CryptographicException) { return null; }
        return new SuperDropId(SHA256.HashData(x963)[..ByteCount]);
    }

    /// <summary>Reads the canonical text only: lower case, other lengths and other separators are not an ID.</summary>
    public static bool TryParse(string? text, [NotNullWhen(true)] out SuperDropId? id)
    {
        id = null;
        if (text is not { Length: 35 } || text[8] != '-' || text[17] != '-' || text[26] != '-') return false;
        var bytes = new byte[ByteCount];
        int buffer = 0, bits = 0, at = 0;
        for (var i = 0; i < text.Length; i++)
        {
            if (i is 8 or 17 or 26) continue;
            var value = Alphabet.IndexOf(text[i]);
            if (value < 0) return false;
            buffer = (buffer << 5) | value;
            bits += 5;
            if (bits < 8) continue;
            bits -= 8;
            bytes[at++] = (byte)(buffer >> bits);
            buffer &= (1 << bits) - 1;
        }
        id = new SuperDropId(bytes);
        return true;
    }

    /// <summary>The ID an instance name names (§1.3). A name mDNS made unique with " (2)" is read too: the suffix is dropped. Null for anything else.</summary>
    public static SuperDropId? ParseInstanceName(string? name)
    {
        if (name is null || !name.StartsWith(InstancePrefix, StringComparison.Ordinal)) return null;
        var rest = name[InstancePrefix.Length..];
        var space = rest.IndexOf(' ');
        if (space >= 0)
        {
            var suffix = rest[space..];
            if (!suffix.StartsWith(" (", StringComparison.Ordinal) || !suffix.EndsWith(')') || suffix.Length <= 3) return null;
            if (!suffix[2..^1].All(c => c is >= '0' and <= '9')) return null;
            rest = rest[..space];
        }
        if (rest.Length != 32) return null;
        var grouped = string.Join('-', Enumerable.Range(0, 4).Select(i => rest.Substring(i * 8, 8)));
        return TryParse(grouped, out var id) ? id : null;
    }

    private static string Encode(byte[] bytes)
    {
        var text = new char[32];
        int buffer = 0, bits = 0, at = 0;
        foreach (var b in bytes)
        {
            buffer = (buffer << 8) | b;
            bits += 8;
            while (bits >= 5)
            {
                bits -= 5;
                text[at++] = Alphabet[(buffer >> bits) & 31];
                buffer &= (1 << bits) - 1;
            }
        }
        return new string(text);
    }

    public bool Equals(SuperDropId? other) => other is not null && _bytes.AsSpan().SequenceEqual(other._bytes);
    public override bool Equals(object? obj) => Equals(obj as SuperDropId);
    public override int GetHashCode() => BitConverter.ToInt32(_bytes);
    /// <summary>Ascending text order (§20.3.4, §20.6 number computers by it).</summary>
    public int CompareTo(SuperDropId? other) => string.CompareOrdinal(Compact, other?.Compact);
    public static bool operator ==(SuperDropId? a, SuperDropId? b) => a is null ? b is null : a.Equals(b);
    public static bool operator !=(SuperDropId? a, SuperDropId? b) => !(a == b);
    public override string ToString() => Text;
}
