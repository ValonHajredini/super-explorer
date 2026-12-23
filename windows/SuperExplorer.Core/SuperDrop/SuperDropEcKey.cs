using System.Security.Cryptography;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>An ECDH key (P-256): the ephemeral keys of §21.3 and §23.4, and the half of an identity that agrees on a secret.</summary>
public interface ISuperDropEcdhKey
{
    /// <summary>The public key as 65 bytes (X9.63, 04 ‖ X ‖ Y).</summary>
    byte[] PublicKey { get; }
    /// <summary>The x coordinate (32 bytes) of the shared point with <paramref name="peerPublicKey"/>. Throws <see cref="CryptographicException"/> for a key that is not a point of P-256.</summary>
    byte[] Agree(ReadOnlySpan<byte> peerPublicKey);
}

/// <summary>
/// A computer's identity key as the radio rules use it (rule book §3): it signs (ECDSA P-256 / SHA-256, the 64-byte raw r ‖ s form) and it agrees on a secret (ECDH).
/// The platform lane's key store (DPAPI) implements it, or hands <see cref="SuperDropEcKey.FromScalar(byte[], byte[]?)"/> the scalar: one CNG key object cannot do both.
/// </summary>
public interface ISuperDropIdentityKey : ISuperDropEcdhKey
{
    byte[] Sign(ReadOnlySpan<byte> data);
}

/// <summary>A P-256 key held in memory, made from a scalar (a vector, or a key store that already unprotected it) or made fresh.</summary>
public sealed class SuperDropEcKey : ISuperDropIdentityKey, IDisposable
{
    private readonly ECDsa _signing;
    private readonly ECDiffieHellman _agreement;
    public byte[] PublicKey { get; }

    private SuperDropEcKey(ECParameters parameters)
    {
        _signing = ECDsa.Create(parameters);
        _agreement = ECDiffieHellman.Create(parameters);
        var q = parameters.Q;
        PublicKey = SuperDropRadioBytes.Join([0x04], q.X!, q.Y!);
    }

    public static SuperDropEcKey Generate()
    {
        using var made = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        return new SuperDropEcKey(made.ExportParameters(true));
    }

    /// <summary>From the 32-byte scalar. Without the public key it is worked out first (a throwaway key from the scalar says it).</summary>
    public static SuperDropEcKey FromScalar(byte[] scalar, byte[]? publicKey = null)
    {
        var parameters = new ECParameters { Curve = ECCurve.NamedCurves.nistP256, D = scalar };
        if (publicKey is { Length: 65 } && publicKey[0] == 4)
            parameters.Q = new ECPoint { X = publicKey[1..33], Y = publicKey[33..65] };
        else
        {
            using var probe = ECDsa.Create(parameters);
            parameters = probe.ExportParameters(true);
        }
        return new SuperDropEcKey(parameters);
    }

    public byte[] Sign(ReadOnlySpan<byte> data) => _signing.SignData(data, HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation);

    public byte[] Agree(ReadOnlySpan<byte> peerPublicKey)
    {
        using var peer = ImportPublic(peerPublicKey);
        return _agreement.DeriveRawSecretAgreement(peer.PublicKey);
    }

    public void Dispose()
    {
        _signing.Dispose();
        _agreement.Dispose();
    }

    private static ECDiffieHellman ImportPublic(ReadOnlySpan<byte> x963)
    {
        if (x963.Length != 65 || x963[0] != 4) throw new CryptographicException("not a P-256 point");
        try { return ECDiffieHellman.Create(new ECParameters { Curve = ECCurve.NamedCurves.nistP256, Q = new ECPoint { X = x963.Slice(1, 32).ToArray(), Y = x963.Slice(33, 32).ToArray() } }); }
        catch (Exception e) when (e is ArgumentException or PlatformNotSupportedException) { throw new CryptographicException("not a P-256 point"); }
    }

    /// <summary>Does <paramref name="signature"/> (64 bytes, r ‖ s) verify over <paramref name="data"/> for this public key? False for any bad input.</summary>
    public static bool Verify(ReadOnlySpan<byte> publicKey, ReadOnlySpan<byte> data, ReadOnlySpan<byte> signature)
    {
        if (publicKey.Length != 65 || publicKey[0] != 4 || signature.Length != 64) return false;
        try
        {
            using var key = ECDsa.Create(new ECParameters { Curve = ECCurve.NamedCurves.nistP256, Q = new ECPoint { X = publicKey.Slice(1, 32).ToArray(), Y = publicKey.Slice(33, 32).ToArray() } });
            return key.VerifyData(data, signature, HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation);
        }
        catch (CryptographicException) { return false; }
    }
}
