using System.Formats.Asn1;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Org.BouncyCastle.Asn1;
using Org.BouncyCastle.Asn1.X509;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>The identity's self-signed certificate (rule book §8.2): only a container for the key; nothing in it is trusted but that key.</summary>
public static class SuperDropCertificate
{
    /// <summary>The DER of a certificate for <paramref name="identity"/>: v3, random positive serial, ecdsa-with-SHA256, CN = the ID text, 2020-01-01 … 9999-12-31, digitalSignature, serverAuth + clientAuth.</summary>
    public static byte[] Make(SuperDropIdentity identity, ECDsa signingKey)
    {
        var subject = new X500DistinguishedNameBuilder();
        subject.Add(new Oid("2.5.4.3"), identity.Id.Text, UniversalTagNumber.UTF8String);
        var name = subject.Build();
        var request = new CertificateRequest(name, signingKey, HashAlgorithmName.SHA256);
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, false));
        request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature, true));
        request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(
            [new Oid("1.3.6.1.5.5.7.3.1"), new Oid("1.3.6.1.5.5.7.3.2")], false));
        var serial = new byte[16];
        RandomNumberGenerator.Fill(serial);
        serial[0] = (byte)(1 + serial[0] % 0x7F); // 1…0x7F: positive, first byte not zero
        using var certificate = request.Create(name, X509SignatureGenerator.CreateForECDsa(signingKey),
            new DateTimeOffset(2020, 1, 1, 0, 0, 0, TimeSpan.Zero), new DateTimeOffset(9999, 12, 31, 23, 59, 59, TimeSpan.Zero), serial);
        return certificate.RawData;
    }
}

/// <summary>Why a line is not the computer that was picked.</summary>
public enum SuperDropPeerVerdict
{
    /// <summary>The key is a P-256 point and, when an ID was expected, it is that one.</summary>
    Ok,
    /// <summary>No certificate, a certificate that cannot be read, a key that is not on P-256.</summary>
    Unusable,
    /// <summary>A good key, but not the computer that was picked (§8.3: "This is not the computer you picked.").</summary>
    WrongComputer,
}

/// <summary>
/// §8.3, the ONE check: the leaf certificate the other side showed → its public key (SubjectPublicKeyInfo → 65-byte X9.63 point) → SHA-256 → the ID of the
/// computer on the other end. Dates, subject, issuer, extensions and chain are never looked at. No code path reaches a conversation without it.
/// </summary>
public static class SuperDropPeerCheck
{
    private const string EcPublicKey = "1.2.840.10045.2.1";
    private const string Prime256v1 = "1.2.840.10045.3.1.7";

    /// <summary>The 65-byte public key of a P-256 certificate, or null for anything else.</summary>
    public static byte[]? PublicKeyOf(ReadOnlySpan<byte> certificateDer)
    {
        try
        {
            if (certificateDer.IsEmpty) return null;
            var structure = X509CertificateStructure.GetInstance(Asn1Object.FromByteArray(certificateDer.ToArray()));
            var info = structure.SubjectPublicKeyInfo;
            if (info.Algorithm.Algorithm.Id != EcPublicKey) return null;
            if (info.Algorithm.Parameters is not DerObjectIdentifier { Id: Prime256v1 }) return null;
            var bits = info.PublicKey;
            if (bits.PadBits != 0) return null;
            var key = bits.GetOctets();
            return key.Length == 65 && key[0] == 4 ? key : null;
        }
        catch (Exception e) when (e is not OutOfMemoryException) { return null; } // hostile bytes: whatever the parser says, it is no key
    }

    /// <summary>The ID of the computer behind a leaf certificate; null when the certificate gives none.</summary>
    public static SuperDropId? IdOf(ReadOnlySpan<byte> certificateDer)
    {
        var key = PublicKeyOf(certificateDer);
        return key is null ? null : SuperDropId.FromPublicKey(key);
    }

    public static SuperDropPeerVerdict Check(ReadOnlySpan<byte> leafCertificateDer, SuperDropId? expected, out SuperDropId? peer)
    {
        peer = IdOf(leafCertificateDer);
        if (peer is null) return SuperDropPeerVerdict.Unusable;
        return expected is not null && peer != expected ? SuperDropPeerVerdict.WrongComputer : SuperDropPeerVerdict.Ok;
    }
}
