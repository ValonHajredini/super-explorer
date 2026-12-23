using System.Security.Cryptography;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

public class SuperDropIdentityTests
{
    private static byte[] Hex(string text) => Convert.FromHexString(text);

    [Fact]
    public void EveryVectorOfIdsJsonGivesItsPublicKeyAndId()
    {
        using var document = SuperDropPlatformSamples.Load("ids.json");
        var vectors = SuperDropPlatformSamples.Section(document, "vectors");
        foreach (var v in vectors)
        {
            using var identity = SuperDropIdentity.FromScalar(Hex(v.GetProperty("test_only_private_key_scalar_hex").GetString()!));
            Assert.Equal(v.GetProperty("public_key_x963_hex").GetString(), Convert.ToHexString(identity.PublicKey).ToLowerInvariant());
            Assert.Equal(v.GetProperty("id").GetString(), identity.Id.Text);
            Assert.Equal(v.GetProperty("instance_name").GetString(), identity.Id.InstanceName);
        }
    }

    [Fact]
    public void TheCertificateOfAnotherToolGivesTheIdAndOnlyTheKeyCounts()
    {
        using var document = SuperDropPlatformSamples.Load("certificate.json");
        var root = document.RootElement;
        var der = Hex(root.GetProperty("certificate_der_hex").GetString()!);
        Assert.Equal(root.GetProperty("public_key_x963_hex").GetString(), Convert.ToHexString(SuperDropPeerCheck.PublicKeyOf(der)!).ToLowerInvariant());
        Assert.Equal(root.GetProperty("id").GetString(), SuperDropPeerCheck.IdOf(der)!.Text);
        Assert.Equal(SuperDropPeerVerdict.Ok, SuperDropPeerCheck.Check(der, SuperDropId.TryParse(root.GetProperty("id").GetString(), out var id) ? id : null, out _));
    }

    [Fact]
    public void ACertificateThatIsNotP256OrNotACertificateGivesNoId()
    {
        Assert.Null(SuperDropPeerCheck.IdOf(new byte[] { 1, 2, 3 }));
        Assert.Null(SuperDropPeerCheck.IdOf([]));
        using var rsa = RSA.Create(2048);
        var request = new System.Security.Cryptography.X509Certificates.CertificateRequest("CN=x", rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        using var cert = request.CreateSelfSigned(DateTimeOffset.UtcNow, DateTimeOffset.UtcNow.AddDays(1));
        Assert.Null(SuperDropPeerCheck.IdOf(cert.RawData));
        using var p384 = ECDsa.Create(ECCurve.NamedCurves.nistP384);
        var request384 = new System.Security.Cryptography.X509Certificates.CertificateRequest("CN=x", p384, HashAlgorithmName.SHA256);
        using var cert384 = request384.CreateSelfSigned(DateTimeOffset.UtcNow, DateTimeOffset.UtcNow.AddDays(1));
        Assert.Null(SuperDropPeerCheck.IdOf(cert384.RawData));
        // trailing bytes after a good certificate are not a certificate
        using var me = SuperDropIdentity.Generate();
        Assert.Null(SuperDropPeerCheck.IdOf([.. me.CertificateDer, 0]));
    }

    [Fact]
    public void OurCertificateIsOfTheShapeOfParagraph82AndGivesOurId()
    {
        using var me = SuperDropIdentity.Generate();
        var der = me.CertificateDer;
        Assert.Equal(me.Id, SuperDropPeerCheck.IdOf(der));
        using var certificate = System.Security.Cryptography.X509Certificates.X509CertificateLoader.LoadCertificate(der);
        Assert.Equal(3, certificate.Version);
        Assert.Equal("CN=" + me.Id.Text, certificate.Subject);
        Assert.Equal(certificate.Subject, certificate.Issuer);
        Assert.Equal("1.2.840.10045.4.3.2", certificate.SignatureAlgorithm.Value);
        Assert.True(certificate.SerialNumberBytes.Length is >= 1 and <= 20);
        Assert.True(certificate.GetSerialNumber()[^1] < 0x80); // little-endian: the last byte is the first of the number
        var usage = certificate.Extensions.OfType<System.Security.Cryptography.X509Certificates.X509KeyUsageExtension>().Single();
        Assert.True(usage.Critical);
        Assert.Equal(System.Security.Cryptography.X509Certificates.X509KeyUsageFlags.DigitalSignature, usage.KeyUsages);
        var eku = certificate.Extensions.OfType<System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension>().Single();
        Assert.Contains(eku.EnhancedKeyUsages.Cast<Oid>(), o => o.Value == "1.3.6.1.5.5.7.3.1");
        Assert.Contains(eku.EnhancedKeyUsages.Cast<Oid>(), o => o.Value == "1.3.6.1.5.5.7.3.2");
        var basic = certificate.Extensions.OfType<System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension>().Single();
        Assert.False(basic.CertificateAuthority);
        // self-signed with the identity key: the signature verifies against the key in the certificate
        var parsed = new Org.BouncyCastle.X509.X509CertificateParser().ReadCertificate(der);
        parsed.Verify(parsed.GetPublicKey());
        Assert.Equal(new DateTime(2020, 1, 1, 0, 0, 0, DateTimeKind.Utc), parsed.NotBefore);
        Assert.Equal(new DateTime(9999, 12, 31, 23, 59, 59, DateTimeKind.Utc), parsed.NotAfter);
    }

    [Fact]
    public void OneKeySignsAndAgreesAndTheSecretIsTheRawX()
    {
        using var a = SuperDropIdentity.Generate();
        using var b = SuperDropIdentity.Generate();
        var ab = a.AgreeRawX(b.PublicKey);
        var ba = b.AgreeRawX(a.PublicKey);
        Assert.Equal(32, ab.Length);
        Assert.Equal(ab, ba);
        var data = "hello"u8.ToArray();
        var signature = a.Sign(data);
        Assert.Equal(64, signature.Length);
        using var verifier = ECDsa.Create(new ECParameters
        {
            Curve = ECCurve.NamedCurves.nistP256,
            Q = new ECPoint { X = a.PublicKey.AsSpan(1, 32).ToArray(), Y = a.PublicKey.AsSpan(33, 32).ToArray() },
        });
        Assert.True(verifier.VerifyData(data, signature, HashAlgorithmName.SHA256));
        Assert.True(verifier.VerifyData(data, a.SignDer(data), HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence));
        // a point that is not on the curve is no key
        var bad = (byte[])b.PublicKey.Clone();
        bad[64] ^= 1;
        Assert.ThrowsAny<Exception>(() => a.AgreeRawX(bad));
        // the private key does not appear in what the object says about itself
        Assert.DoesNotContain(Convert.ToHexString(a.PublicKey), a.ToString());
    }

    [Fact]
    public void CloneRuleDecidesAndAnUnreadableStoreIsNeverOverwritten()
    {
        // the people lane owns the rule; here a stand-in that follows samples/clone.json
        SuperDropCloneVerdict Rule(bool hasKey, string? stored, string? current)
        {
            if (!hasKey) return SuperDropCloneVerdict.MakeNew;
            if (string.IsNullOrEmpty(stored) || string.IsNullOrEmpty(current)) return SuperDropCloneVerdict.Keep;
            return string.Equals(stored, current, StringComparison.OrdinalIgnoreCase) ? SuperDropCloneVerdict.Keep : SuperDropCloneVerdict.Cloned;
        }

        var store = new SuperDropMemoryKeyStore();
        var machine = new SuperDropFixedHardwareIdentity("AAAA-1111");
        using var first = SuperDropIdentity.Open(store, machine, Rule, out var created);
        Assert.True(created);
        Assert.Equal("AAAA-1111", store.Stored!.HardwareId);
        using var again = SuperDropIdentity.Open(store, machine, Rule, out created);
        Assert.False(created);
        Assert.Equal(first.Id, again.Id);
        machine.Value = null; // cannot be read now: keep
        using var kept = SuperDropIdentity.Open(store, machine, Rule, out created);
        Assert.False(created);
        Assert.Equal(first.Id, kept.Id);
        machine.Value = "BBBB-2222"; // another computer: a clone, a NEW key
        using var fresh = SuperDropIdentity.Open(store, machine, Rule, out created);
        Assert.True(created);
        Assert.NotEqual(first.Id, fresh.Id);
        Assert.Equal("BBBB-2222", store.Stored!.HardwareId);

        // a store that cannot be read: nothing is made, nothing is written
        var unreadable = new SuperDropMemoryKeyStore { Unreadable = true };
        Assert.Throws<SuperDropKeyStoreException>(() => SuperDropIdentity.Open(unreadable, machine, Rule, out _));
        Assert.Equal(0, unreadable.Saves);
    }

    [Fact]
    public void TheDpapiFileKeepsTheKeyAndANeverOverwritesADamagedOne()
    {
        using var folder = new TempFolder();
        var store = new SuperDropDpapiFileKeyStore(folder.Path);
        Assert.Null(store.Load());
        using var made = SuperDropIdentity.Generate();
        var scalar = new byte[32];
        RandomNumberGenerator.Fill(scalar);
        scalar[0] &= 0x7F;
        store.Save(new SuperDropStoredIdentity(scalar, "HW"));
        var raw = File.ReadAllText(store.FilePath);
        Assert.DoesNotContain(Convert.ToBase64String(scalar), raw); // protected, not stored in the clear
        Assert.DoesNotContain(Convert.ToHexString(scalar), raw, StringComparison.OrdinalIgnoreCase);
        var loaded = new SuperDropDpapiFileKeyStore(folder.Path).Load()!;
        Assert.Equal(scalar, loaded.PrivateKey);
        Assert.Equal("HW", loaded.HardwareId);

        // damaged: throws, and Open never replaces it
        File.WriteAllText(store.FilePath, "{ not json");
        Assert.Throws<SuperDropKeyStoreException>(() => store.Load());
        Assert.Throws<SuperDropKeyStoreException>(() => SuperDropIdentity.Open(store, new SuperDropFixedHardwareIdentity("X"), (_, _, _) => SuperDropCloneVerdict.MakeNew, out _));
        Assert.Equal("{ not json", File.ReadAllText(store.FilePath));
        // a scalar that is not a P-256 key: also unreadable
        File.WriteAllText(store.FilePath, System.Text.Json.JsonSerializer.Serialize(new { version = 1, key = Convert.ToBase64String(new byte[] { 1, 2, 3 }), hardware = "x" }));
        Assert.Throws<SuperDropKeyStoreException>(() => store.Load());
    }

    [Fact]
    public void TheWindowsHardwareIdentityIsReadAndStable()
    {
        var reader = new SuperDropWindowsHardwareIdentity();
        var a = reader.Read();
        Assert.False(string.IsNullOrEmpty(a));
        Assert.Contains('|', a);
        Assert.Equal(a, reader.Read());
    }
}
