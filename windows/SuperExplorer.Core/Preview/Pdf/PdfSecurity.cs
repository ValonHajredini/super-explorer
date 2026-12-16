using System.Security.Cryptography;
using System.Text;

namespace SuperExplorer.Core;

/// <summary>
/// The standard security handler of a PDF, revisions 2 to 4 (RC4 40 to 128 bit, AES-128): enough to read the text and the links of a
/// locked file once the user has typed the password. Revisions 5 and 6 (AES-256) are recognised and left unread (<see cref="Supported"/>
/// false): the page still draws, only Find and links need this. The password is a method argument and is never kept.
/// </summary>
internal sealed class PdfSecurity
{
    private static readonly byte[] Padding =
    [
        0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
        0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
    ];

    public enum Method { None, Rc4, AesV2 }

    private byte[]? key;
    private readonly Method streams, strings;
    private readonly bool encryptMetadata;

    public bool Supported { get; }
    public bool Authenticated => key != null;
    public int Revision { get; }

    private PdfSecurity(bool supported, int revision, Method streams, Method strings, bool encryptMetadata)
    {
        Supported = supported;
        Revision = revision;
        this.streams = streams;
        this.strings = strings;
        this.encryptMetadata = encryptMetadata;
    }

    private byte[] owner = [], user = [];
    private int permissions;
    private byte[] id0 = [];
    private int keyLength = 5;

    /// <summary>Reads the /Encrypt dictionary and tries <paramref name="password"/> (null = the empty one) as the user password.</summary>
    public static PdfSecurity Open(PdfDict encrypt, byte[] firstId, Func<object?, object?> resolve, string? password)
    {
        if (resolve(encrypt.GetValueOrDefault("Filter")) is not PdfName { Value: "Standard" }) return new PdfSecurity(false, 0, Method.None, Method.None, true);
        var v = Int(resolve(encrypt.GetValueOrDefault("V")), 0);
        var r = Int(resolve(encrypt.GetValueOrDefault("R")), 2);
        var encryptMetadata = resolve(encrypt.GetValueOrDefault("EncryptMetadata")) is not false;
        var streams = Method.Rc4;
        var strings = Method.Rc4;
        var length = Int(resolve(encrypt.GetValueOrDefault("Length")), 40);
        var supported = v is 1 or 2 or 4 && r is 2 or 3 or 4;
        if (v == 4 && resolve(encrypt.GetValueOrDefault("CF")) is PdfDict filters)
        {
            streams = MethodOf(encrypt, "StmF", filters, resolve, ref length);
            strings = MethodOf(encrypt, "StrF", filters, resolve, ref length);
        }
        var security = new PdfSecurity(supported, r, streams, strings, encryptMetadata);
        if (!supported) return security;
        security.keyLength = r == 2 || v == 1 ? 5 : Math.Clamp(length / 8, 5, 16);
        security.owner = (resolve(encrypt.GetValueOrDefault("O")) as PdfString)?.Bytes ?? [];
        security.user = (resolve(encrypt.GetValueOrDefault("U")) as PdfString)?.Bytes ?? [];
        security.permissions = resolve(encrypt.GetValueOrDefault("P")) is long p ? unchecked((int)p) : 0;
        security.id0 = firstId;
        security.key = security.Authenticate(password ?? "");
        return security;
    }

    private static int Int(object? value, int otherwise) => value switch { long l => (int)Math.Clamp(l, int.MinValue, int.MaxValue), double d => (int)Math.Clamp(d, int.MinValue, int.MaxValue), _ => otherwise };

    private static Method MethodOf(PdfDict encrypt, string which, PdfDict filters, Func<object?, object?> resolve, ref int length)
    {
        if (resolve(encrypt.GetValueOrDefault(which)) is not PdfName name || name.Value == "Identity") return Method.None;
        if (resolve(filters.GetValueOrDefault(name.Value)) is not PdfDict filter) return Method.None;
        if (Int(resolve(filter.GetValueOrDefault("Length")), 0) is var n && n > 0) length = n <= 40 ? n * 8 : n; // bytes in some files, bits in others
        return resolve(filter.GetValueOrDefault("CFM")) switch
        {
            PdfName { Value: "V2" } => Method.Rc4,
            PdfName { Value: "AESV2" } => Method.AesV2,
            _ => Method.None,
        };
    }

    /// <summary>Algorithms 2 and 6: the file key when <paramref name="password"/> is the user password, else null.</summary>
    private byte[]? Authenticate(string password)
    {
        var padded = Pad(password);
        using var md5 = MD5.Create();
        var input = new List<byte>(padded);
        input.AddRange(owner.Take(32));
        input.AddRange(BitConverter.GetBytes(permissions));
        input.AddRange(id0);
        if (Revision >= 4 && !encryptMetadata) input.AddRange([0xFF, 0xFF, 0xFF, 0xFF]);
        var hash = md5.ComputeHash([.. input]);
        if (Revision >= 3)
            for (var i = 0; i < 50; i++) hash = md5.ComputeHash(hash, 0, keyLength);
        var candidate = hash[..keyLength];

        if (Revision == 2)
            return user.Length >= 32 && Rc4(candidate, Padding).AsSpan().SequenceEqual(user.AsSpan(0, 32)) ? candidate : null;
        var check = md5.ComputeHash([.. Padding, .. id0]);
        var encrypted = Rc4(candidate, check);
        for (var i = 1; i <= 19; i++) encrypted = Rc4(candidate.Select(b => (byte)(b ^ i)).ToArray(), encrypted);
        return user.Length >= 16 && encrypted.AsSpan(0, 16).SequenceEqual(user.AsSpan(0, 16)) ? candidate : null;
    }

    private static byte[] Pad(string password)
    {
        var bytes = Encoding.Latin1.GetBytes(password);
        var padded = new byte[32];
        var n = Math.Min(32, bytes.Length);
        Array.Copy(bytes, padded, n);
        Array.Copy(Padding, 0, padded, n, 32 - n);
        return padded;
    }

    private byte[] ObjectKey(int number, int generation, bool aes)
    {
        var input = new List<byte>(key!)
        {
            (byte)number, (byte)(number >> 8), (byte)(number >> 16), (byte)generation, (byte)(generation >> 8),
        };
        if (aes) input.AddRange("sAlT"u8.ToArray());
        return MD5.HashData([.. input])[..Math.Min(key!.Length + 5, 16)];
    }

    public byte[] DecryptStream(byte[] data, int number, int generation) => Decrypt(data, number, generation, streams);

    public byte[] DecryptString(byte[] data, int number, int generation) => Decrypt(data, number, generation, strings);

    private byte[] Decrypt(byte[] data, int number, int generation, Method method)
    {
        if (key == null || method == Method.None) return data;
        var objectKey = ObjectKey(number, generation, method == Method.AesV2);
        if (method == Method.Rc4) return Rc4(objectKey, data);
        if (data.Length < 32 || (data.Length - 16) % 16 != 0) return [];
        try
        {
            using var aes = Aes.Create();
            aes.Key = objectKey;
            return aes.DecryptCbc(data.AsSpan(16), data.AsSpan(0, 16), PaddingMode.PKCS7);
        }
        catch (CryptographicException) { return []; }
    }

    internal static byte[] Rc4(byte[] key, byte[] data)
    {
        var s = new byte[256];
        for (var i = 0; i < 256; i++) s[i] = (byte)i;
        var j = 0;
        for (var i = 0; i < 256; i++)
        {
            j = (j + s[i] + key[i % key.Length]) & 255;
            (s[i], s[j]) = (s[j], s[i]);
        }
        var output = new byte[data.Length];
        int a = 0, b = 0;
        for (var n = 0; n < data.Length; n++)
        {
            a = (a + 1) & 255;
            b = (b + s[a]) & 255;
            (s[a], s[b]) = (s[b], s[a]);
            output[n] = (byte)(data[n] ^ s[(s[a] + s[b]) & 255]);
        }
        return output;
    }
}
