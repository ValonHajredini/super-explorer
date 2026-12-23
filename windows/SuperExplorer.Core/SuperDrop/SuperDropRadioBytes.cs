using System.Security.Cryptography;
using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>Small byte helpers the radio rules share: hex, big-endian numbers and a length-checked reader (a short message is a null, never an exception).</summary>
public static class SuperDropRadioBytes
{
    public static string Hex(ReadOnlySpan<byte> bytes) => Convert.ToHexStringLower(bytes);

    /// <summary>Lower- or upper-case hex; null for an odd length or a character that is not a digit.</summary>
    public static byte[]? FromHex(string? text)
    {
        if (text is null || text.Length % 2 != 0) return null;
        try { return Convert.FromHexString(text); }
        catch (FormatException) { return null; }
    }

    public static bool IsLowerHex(string? text, int length)
    {
        if (text is null || text.Length != length) return false;
        foreach (var c in text) if (!(c is >= '0' and <= '9' or >= 'a' and <= 'f')) return false;
        return true;
    }

    public static byte[] U16(ushort value) => [(byte)(value >> 8), (byte)value];
    public static byte[] U32(uint value) => [(byte)(value >> 24), (byte)(value >> 16), (byte)(value >> 8), (byte)value];
    public static byte[] U64(ulong value)
    {
        var bytes = new byte[8];
        for (var i = 0; i < 8; i++) bytes[i] = (byte)(value >> (56 - 8 * i));
        return bytes;
    }

    public static byte[] Join(params byte[][] parts)
    {
        var length = 0;
        foreach (var p in parts) length += p.Length;
        var all = new byte[length];
        var at = 0;
        foreach (var p in parts) { p.CopyTo(all, at); at += p.Length; }
        return all;
    }

    public static byte[] Ascii(string text) => Encoding.ASCII.GetBytes(text);

    /// <summary>Equal bytes, compared without stopping at the first difference (the length is not secret).</summary>
    public static bool EqualInConstantTime(ReadOnlySpan<byte> a, ReadOnlySpan<byte> b) => a.Length == b.Length && CryptographicOperations.FixedTimeEquals(a, b);

    /// <summary>A reader over bytes: every read checks the length.</summary>
    public ref struct Reader
    {
        private readonly ReadOnlySpan<byte> _bytes;
        private int _offset;
        public Reader(ReadOnlySpan<byte> bytes) { _bytes = bytes; _offset = 0; }
        public readonly int Remaining => _bytes.Length - _offset;
        public bool Take(int n, out ReadOnlySpan<byte> value)
        {
            if (n < 0 || Remaining < n) { value = default; return false; }
            value = _bytes.Slice(_offset, n);
            _offset += n;
            return true;
        }
        public bool U8(out byte value)
        {
            if (!Take(1, out var s)) { value = 0; return false; }
            value = s[0];
            return true;
        }
        public bool U16(out ushort value)
        {
            if (!Take(2, out var s)) { value = 0; return false; }
            value = (ushort)(s[0] << 8 | s[1]);
            return true;
        }
        public bool U32(out uint value)
        {
            if (!Take(4, out var s)) { value = 0; return false; }
            value = (uint)(s[0] << 24 | s[1] << 16 | s[2] << 8 | s[3]);
            return true;
        }
        public bool U64(out ulong value)
        {
            if (!Take(8, out var s)) { value = 0; return false; }
            ulong v = 0;
            foreach (var b in s) v = v << 8 | b;
            value = v;
            return true;
        }
    }
}
