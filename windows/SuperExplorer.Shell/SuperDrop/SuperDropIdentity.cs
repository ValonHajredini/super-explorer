using System.Security.Cryptography;
using System.Text.Json;
using Org.BouncyCastle.Asn1.Nist;
using Org.BouncyCastle.Crypto.Agreement;
using Org.BouncyCastle.Crypto.Parameters;
using BigInteger = Org.BouncyCastle.Math.BigInteger;
using Windows.Win32;
using Windows.Win32.Security.Cryptography;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>What is kept of this computer's identity (rule book §3.1, §3.3): the private scalar (32 bytes, big-endian) and the hardware identity it was made on.</summary>
public sealed record SuperDropStoredIdentity(byte[] PrivateKey, string? HardwareId);

/// <summary>What a store holds, without throwing: nothing, a key, or something that cannot be opened (with the hardware identity that stands beside it in the clear, when it can be read).</summary>
public sealed record SuperDropKeyStoreState(bool Exists, SuperDropStoredIdentity? Identity, string? Hardware, string? Problem)
{
    public bool Readable => Exists && Identity is not null;
    public static readonly SuperDropKeyStoreState Empty = new(false, null, null, null);
}

/// <summary>Writing failed (disk, rights). Nothing was replaced.</summary>
public sealed class SuperDropKeyStoreException(string message, Exception? inner = null) : Exception(message, inner);

/// <summary>Where the identity key lives. Never overwrites something it cannot read.</summary>
public interface ISuperDropKeyStore
{
    /// <summary>"dpapi-file" | "memory": what the test state says.</summary>
    string Name { get; }
    SuperDropKeyStoreState Inspect();
    void Save(SuperDropStoredIdentity identity);
    /// <summary>Moves an unreadable store aside (kept, never deleted) so a new identity can be made after a clone.</summary>
    void SetAsideUnreadable();
}

/// <summary>For tests: the key lives in memory. <see cref="Unreadable"/> makes it look like a store that cannot be opened.</summary>
public sealed class SuperDropMemoryKeyStore : ISuperDropKeyStore
{
    public string Name => "memory";
    public SuperDropStoredIdentity? Stored { get; set; }
    public bool Unreadable { get; set; }
    public int Saves { get; private set; }
    public int SetAsides { get; private set; }
    public SuperDropKeyStoreState Inspect() =>
        Stored is null ? SuperDropKeyStoreState.Empty
        : Unreadable ? new(true, null, Stored.HardwareId, "The key store is unreadable.")
        : new(true, Stored, Stored.HardwareId, null);
    public void Save(SuperDropStoredIdentity identity) { Stored = identity; Unreadable = false; Saves++; }
    public void SetAsideUnreadable() { SetAsides++; Stored = null; Unreadable = false; }
}

/// <summary>
/// <c>&lt;user data&gt;\superdrop\identity.json</c>: <c>{"version":1,"key":"&lt;base64 of the DPAPI-protected scalar&gt;","hardware":"…"}</c>. The scalar is protected for the
/// current user with an entropy of our own; the hardware identity stands in the clear beside it, so a blob that cannot be opened (a restored backup, another
/// user's) can still be told from a clone (§3.3). A file that cannot be read is never replaced; it is moved aside only by <see cref="SetAsideUnreadable"/>.
/// </summary>
public sealed class SuperDropDpapiFileKeyStore : ISuperDropKeyStore
{
    private static readonly byte[] Entropy = "app.superexplorer.superdrop.identity.v1"u8.ToArray();
    private readonly string _file;

    public SuperDropDpapiFileKeyStore(string userDataFolder) => _file = Path.Combine(userDataFolder, "superdrop", "identity.json");

    public string Name => "dpapi-file";
    public string FilePath => _file;

    public SuperDropKeyStoreState Inspect()
    {
        if (!File.Exists(_file)) return SuperDropKeyStoreState.Empty;
        string? hardware = null;
        try
        {
            using var document = JsonDocument.Parse(File.ReadAllBytes(_file));
            var root = document.RootElement;
            hardware = root.TryGetProperty("hardware", out var h) && h.ValueKind == JsonValueKind.String ? h.GetString() : null;
            if (root.GetProperty("version").GetInt32() != 1) return new(true, null, hardware, "The identity file is from another version.");
            var scalar = Unprotect(Convert.FromBase64String(root.GetProperty("key").GetString()!));
            if (!SuperDropIdentity.IsValidScalar(scalar)) return new(true, null, hardware, "The stored key is not a valid P-256 key.");
            return new(true, new SuperDropStoredIdentity(scalar, hardware), hardware, null);
        }
        catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException or FormatException or IOException or UnauthorizedAccessException or CryptographicException)
        {
            return new(true, null, hardware, "The identity file cannot be read.");
        }
    }

    public void Save(SuperDropStoredIdentity identity)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(_file)!);
            var json = JsonSerializer.SerializeToUtf8Bytes(new { version = 1, key = Convert.ToBase64String(Protect(identity.PrivateKey)), hardware = identity.HardwareId });
            var temporary = Path.Combine(Path.GetDirectoryName(_file)!, ".identity-" + Guid.NewGuid().ToString("N") + ".tmp");
            File.WriteAllBytes(temporary, json);
            File.Move(temporary, _file, overwrite: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException)
        {
            throw new SuperDropKeyStoreException("The identity file could not be written.", e);
        }
    }

    public void SetAsideUnreadable()
    {
        try
        {
            if (File.Exists(_file)) File.Move(_file, Path.Combine(Path.GetDirectoryName(_file)!, "identity.unreadable-" + DateTime.UtcNow.ToString("yyyyMMddHHmmssfff") + ".json"));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            throw new SuperDropKeyStoreException("The unreadable identity file could not be moved aside.", e);
        }
    }

    private static unsafe byte[] Protect(byte[] plain)
    {
        fixed (byte* p = plain)
        fixed (byte* e = Entropy)
        {
            var input = new CRYPT_INTEGER_BLOB { cbData = (uint)plain.Length, pbData = p };
            var entropy = new CRYPT_INTEGER_BLOB { cbData = (uint)Entropy.Length, pbData = e };
            CRYPT_INTEGER_BLOB output;
            if (!PInvoke.CryptProtectData(&input, default(Windows.Win32.Foundation.PCWSTR), &entropy, null, null, 0, &output)) throw new CryptographicException("CryptProtectData failed.");
            try { return new ReadOnlySpan<byte>(output.pbData, (int)output.cbData).ToArray(); } finally { PInvoke.LocalFree((Windows.Win32.Foundation.HLOCAL)output.pbData); }
        }
    }

    private static unsafe byte[] Unprotect(byte[] sealedBytes)
    {
        fixed (byte* p = sealedBytes)
        fixed (byte* e = Entropy)
        {
            var input = new CRYPT_INTEGER_BLOB { cbData = (uint)sealedBytes.Length, pbData = p };
            var entropy = new CRYPT_INTEGER_BLOB { cbData = (uint)Entropy.Length, pbData = e };
            CRYPT_INTEGER_BLOB output;
            if (!PInvoke.CryptUnprotectData(&input, null, &entropy, null, null, 0, &output)) throw new CryptographicException("CryptUnprotectData failed.");
            try { return new ReadOnlySpan<byte>(output.pbData, (int)output.cbData).ToArray(); } finally { PInvoke.LocalFree((Windows.Win32.Foundation.HLOCAL)output.pbData); }
        }
    }
}

/// <summary>The hardware identity of §3.3: Windows is the <c>MachineGuid</c> of <c>HKLM\SOFTWARE\Microsoft\Cryptography</c> joined with the system volume's serial.</summary>
public interface ISuperDropHardwareIdentity
{
    /// <summary>null or empty = cannot be read now (the key is then kept).</summary>
    string? Read();
}

public sealed class SuperDropFixedHardwareIdentity(string? value) : ISuperDropHardwareIdentity
{
    public string? Value { get; set; } = value;
    public string? Read() => Value;
}

public sealed class SuperDropWindowsHardwareIdentity : ISuperDropHardwareIdentity
{
    public string? Read()
    {
        try
        {
            using var view = Microsoft.Win32.RegistryKey.OpenBaseKey(Microsoft.Win32.RegistryHive.LocalMachine, Microsoft.Win32.RegistryView.Registry64);
            using var key = view.OpenSubKey(@"SOFTWARE\Microsoft\Cryptography");
            var guid = key?.GetValue("MachineGuid") as string;
            if (string.IsNullOrWhiteSpace(guid)) return null;
            var serial = SystemVolumeSerial();
            return serial is null ? null : guid.Trim() + "|" + serial;
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { return null; }
    }

    private static string? SystemVolumeSerial()
    {
        try
        {
            var root = Path.GetPathRoot(Environment.SystemDirectory);
            if (string.IsNullOrEmpty(root)) return null;
            if (!PInvoke.GetVolumeInformation(root, default, out var serial, out _, out _, default)) return null;
            return serial.ToString("X8");
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { return null; }
    }
}

/// <summary>The outcome of opening the identity at a start. <see cref="Identity"/> is null only when Super Drop must stay off (<see cref="Problem"/> says why).</summary>
public sealed record SuperDropIdentityOpened(SuperDropIdentity? Identity, bool Created, SuperDropCloneRule.Verdict Verdict, string? Problem);

/// <summary>
/// This computer's identity for the session: the one P-256 key, which signs (ECDSA, TLS and §21/§23) and agrees on secrets (ECDH, raw x, §23) — two
/// different .NET key objects over the same scalar, because one CNG key object cannot do both. The scalar never leaves this class: not in a log,
/// not in an exception, not in <see cref="ToString"/>.
/// </summary>
public sealed class SuperDropIdentity : IDisposable
{
    private readonly byte[] _d;
    private readonly ECDsa _signer;

    private SuperDropIdentity(byte[] scalar)
    {
        _d = (byte[])scalar.Clone();
        var q = Q(scalar);
        PublicKey = q;
        Id = SuperDropId.FromPublicKey(q) ?? throw new CryptographicException("The key is not a point of P-256.");
        _signer = ECDsa.Create(new ECParameters
        {
            Curve = System.Security.Cryptography.ECCurve.NamedCurves.nistP256,
            D = scalar,
            Q = new System.Security.Cryptography.ECPoint { X = q.AsSpan(1, 32).ToArray(), Y = q.AsSpan(33, 32).ToArray() },
        });
    }

    public SuperDropId Id { get; }

    private byte[]? _certificate;
    /// <summary>The self-signed certificate of §8.2 for this key (made once per run).</summary>
    public byte[] CertificateDer => _certificate ??= SuperDropCertificate.Make(this, _signer);
    /// <summary>The public key, X9.63 uncompressed (65 bytes).</summary>
    public byte[] PublicKey { get; }

    private static readonly Org.BouncyCastle.Asn1.X9.X9ECParameters Curve = NistNamedCurves.GetByName("P-256");
    private static readonly ECDomainParameters Domain = new(Curve);

    public static bool IsValidScalar(ReadOnlySpan<byte> scalar)
    {
        if (scalar.Length != 32) return false;
        var d = new BigInteger(1, scalar.ToArray());
        return d.SignValue > 0 && d.CompareTo(Curve.N) < 0;
    }

    private static byte[] Q(byte[] scalar) => Curve.G.Multiply(new BigInteger(1, scalar)).Normalize().GetEncoded(false);

    /// <summary>A key made from a scalar (a test, or a stored identity).</summary>
    public static SuperDropIdentity FromScalar(byte[] scalar) =>
        IsValidScalar(scalar) ? new SuperDropIdentity(scalar) : throw new CryptographicException("That is not a P-256 private key.");

    public static SuperDropIdentity Generate()
    {
        var scalar = new byte[32];
        do { RandomNumberGenerator.Fill(scalar); } while (!IsValidScalar(scalar));
        return new SuperDropIdentity(scalar);
    }

    /// <summary>
    /// Opens (or makes) the identity at a start by the clone rule of Core (<see cref="SuperDropCloneRule.DecideIdentity"/>, §3.3): no key = make one; the same hardware = keep;
    /// another hardware = a clone, a NEW key (an unreadable old file is kept aside); a hardware that cannot be read = keep. A store that cannot be opened on the same
    /// hardware (or with no hardware to compare) leaves Super Drop OFF with a reason and nothing is written; <see cref="MakeNew"/> is the person's "Make a new identity".
    /// </summary>
    public static SuperDropIdentityOpened Open(ISuperDropKeyStore store, ISuperDropHardwareIdentity hardware)
    {
        var state = store.Inspect();
        var current = hardware.Read();
        var verdict = SuperDropCloneRule.DecideIdentity(state.Exists, state.Readable, state.Hardware, current);
        switch (verdict)
        {
            case SuperDropCloneRule.Verdict.Keep:
                return new(FromScalar(state.Identity!.PrivateKey), false, verdict, null);
            case SuperDropCloneRule.Verdict.Off:
                return new(null, false, verdict, state.Problem ?? "The identity cannot be opened.");
            default:
                if (state.Exists && !state.Readable) store.SetAsideUnreadable(); // a clone: the old file is kept, not overwritten
                return new(CreateAndStore(store, current), true, verdict, null);
        }
    }

    /// <summary>The person asked for a new identity: the old file (if any) is moved aside, a new key is made and stored.</summary>
    public static SuperDropIdentity MakeNew(ISuperDropKeyStore store, ISuperDropHardwareIdentity hardware)
    {
        if (store.Inspect().Exists) store.SetAsideUnreadable();
        return CreateAndStore(store, hardware.Read());
    }

    private static SuperDropIdentity CreateAndStore(ISuperDropKeyStore store, string? current)
    {
        var fresh = Generate();
        store.Save(new SuperDropStoredIdentity(fresh._d, string.IsNullOrEmpty(current) ? null : current));
        return fresh;
    }

    /// <summary>ECDSA over SHA-256, the signature as r ‖ s (64 bytes, IEEE P1363) — what §21 and §23 carry.</summary>
    public byte[] Sign(ReadOnlySpan<byte> data) => _signer.SignData(data.ToArray(), HashAlgorithmName.SHA256);

    /// <summary>ECDSA over SHA-256, DER encoded (TLS and X.509).</summary>
    public byte[] SignDer(ReadOnlySpan<byte> data) => _signer.SignData(data.ToArray(), HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence);

    /// <summary>ECDH with a peer's public key (X9.63, 65 bytes): the raw x coordinate, 32 bytes. Throws for a point that is not on the curve.</summary>
    public byte[] AgreeRawX(ReadOnlySpan<byte> peerPublicKey)
    {
        var point = Curve.Curve.DecodePoint(peerPublicKey.ToArray());
        var agreement = new ECDHBasicAgreement();
        agreement.Init(new ECPrivateKeyParameters(new BigInteger(1, _d), Domain));
        var x = agreement.CalculateAgreement(new ECPublicKeyParameters(point, Domain));
        var bytes = x.ToByteArrayUnsigned();
        var padded = new byte[32];
        bytes.CopyTo(padded, 32 - bytes.Length);
        return padded;
    }

    internal byte[] ExportScalarForTests() => (byte[])_d.Clone();

    internal ECPrivateKeyParameters BouncyCastlePrivateKey() => new(new BigInteger(1, _d), Domain);

    public override string ToString() => "SuperDropIdentity(" + Id.Short + ")";

    public void Dispose()
    {
        _signer.Dispose();
        Array.Clear(_d);
    }
}
