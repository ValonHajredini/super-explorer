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
    public void TheMacsOwnReaderWalkFindsTheKeyInOurCertificateAndItsFieldsAreAsRequired()
    {
        using var me = SuperDropIdentity.Generate();
        // the walk of SuperDropCertificate.swift: Certificate { TBS { [0] version?, serial, sigAlg, issuer, validity, subject, SPKI } }
        var certificate = new System.Formats.Asn1.AsnReader(me.CertificateDer, System.Formats.Asn1.AsnEncodingRules.DER).ReadSequence();
        var tbs = certificate.ReadSequence();
        if (tbs.PeekTag().TagClass == System.Formats.Asn1.TagClass.ContextSpecific) tbs.ReadEncodedValue();
        var serial = tbs.ReadIntegerBytes().ToArray();
        Assert.InRange(serial.Length, 1, 20);
        Assert.True(serial[0] < 0x80, "positive");
        tbs.ReadEncodedValue(); // signature
        tbs.ReadEncodedValue(); // issuer
        var validity = tbs.ReadSequence();
        validity.ReadEncodedValue();
        Assert.Equal(0x18, validity.PeekEncodedValue().Span[0]); // notAfter 9999 as GeneralizedTime
        tbs.ReadEncodedValue(); // subject
        var spki = tbs.ReadSequence();
        var algorithm = spki.ReadSequence();
        Assert.Equal("1.2.840.10045.2.1", algorithm.ReadObjectIdentifier());
        Assert.Equal("1.2.840.10045.3.1.7", algorithm.ReadObjectIdentifier()); // a named curve, not explicit parameters
        Assert.False(algorithm.HasData);
        var bits = spki.ReadBitString(out var unused);
        Assert.Equal(0, unused);
        Assert.Equal(65, bits.Length);
        Assert.Equal(4, bits[0]); // uncompressed
        Assert.Equal(me.PublicKey, bits);
        Assert.False(spki.HasData);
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
    public void EveryVectorOfCloneJsonDecidesAsTheCoreRuleAndOpenFollowsIt()
    {
        using var document = SuperDropPlatformSamples.Load("clone.json");
        foreach (var c in SuperDropPlatformSamples.Section(document, "cases"))
        {
            var hasKey = c.GetProperty("has_key").GetBoolean();
            string? Str(string n) => c.GetProperty(n).ValueKind == System.Text.Json.JsonValueKind.Null ? null : c.GetProperty(n).GetString();
            var store = new SuperDropMemoryKeyStore();
            using var original = hasKey ? SuperDropIdentity.Generate() : null;
            if (hasKey) store.Stored = new SuperDropStoredIdentity(original!.PrivateScalarForTests(), Str("stored"));
            var opened = SuperDropIdentity.Open(store, new SuperDropFixedHardwareIdentity(Str("current")));
            var expected = c.GetProperty("verdict").GetString();
            using var identity = opened.Identity!;
            switch (expected)
            {
                case "make-new": Assert.True(opened.Created); break;
                case "keep": Assert.False(opened.Created); Assert.Equal(original!.Id, identity.Id); break;
                case "cloned": Assert.True(opened.Created); Assert.NotEqual(original!.Id, identity.Id); break;
                default: Assert.Fail("unknown verdict " + expected); break;
            }
        }
    }

    [Fact]
    public void AnUnreadableStoreIsOffOnTheSameHardwareAndAClonedKeyOnOtherHardware()
    {
        var store = new SuperDropMemoryKeyStore { Stored = new SuperDropStoredIdentity([1], "HW-1"), Unreadable = true };
        var same = SuperDropIdentity.Open(store, new SuperDropFixedHardwareIdentity("hw-1")); // compared without regard to case
        Assert.Null(same.Identity);
        Assert.Equal(SuperDropCloneRule.Verdict.Off, same.Verdict);
        Assert.False(string.IsNullOrEmpty(same.Problem));
        Assert.Equal(0, store.Saves);
        Assert.Equal(0, store.SetAsides);
        var unknown = SuperDropIdentity.Open(store, new SuperDropFixedHardwareIdentity(null));
        Assert.Null(unknown.Identity);
        Assert.Equal(0, store.Saves);

        var moved = SuperDropIdentity.Open(store, new SuperDropFixedHardwareIdentity("HW-2")); // another computer: a clone
        Assert.NotNull(moved.Identity);
        Assert.True(moved.Created);
        Assert.Equal(1, store.SetAsides);
        Assert.Equal("HW-2", store.Stored!.HardwareId);
        moved.Identity!.Dispose();

        // the person's "Make a new identity"
        var unreadable = new SuperDropMemoryKeyStore { Stored = new SuperDropStoredIdentity([1], "HW-1"), Unreadable = true };
        using var made = SuperDropIdentity.MakeNew(unreadable, new SuperDropFixedHardwareIdentity("HW-1"));
        Assert.Equal(1, unreadable.SetAsides);
        Assert.Equal(1, unreadable.Saves);
    }

    [Fact]
    public void TheDpapiFileKeepsTheKeyAndNeverOverwritesADamagedOne()
    {
        using var folder = new TempFolder();
        var store = new SuperDropDpapiFileKeyStore(folder.Path);
        Assert.False(store.Inspect().Exists);
        var scalar = new byte[32];
        RandomNumberGenerator.Fill(scalar);
        scalar[0] &= 0x7F;
        store.Save(new SuperDropStoredIdentity(scalar, "HW"));
        var raw = File.ReadAllText(store.FilePath);
        Assert.DoesNotContain(Convert.ToBase64String(scalar), raw); // protected, not stored in the clear
        Assert.DoesNotContain(Convert.ToHexString(scalar), raw, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("\"HW\"", raw); // the hardware stands in the clear beside it
        var loaded = new SuperDropDpapiFileKeyStore(folder.Path).Inspect();
        Assert.Equal(scalar, loaded.Identity!.PrivateKey);
        Assert.Equal("HW", loaded.Hardware);

        // a blob that cannot be opened (someone else's) keeps its hardware readable and is never replaced by Open on the same hardware
        File.WriteAllText(store.FilePath, System.Text.Json.JsonSerializer.Serialize(new { version = 1, key = Convert.ToBase64String(new byte[] { 1, 2, 3 }), hardware = "HW" }));
        var state = store.Inspect();
        Assert.True(state.Exists);
        Assert.False(state.Readable);
        Assert.Equal("HW", state.Hardware);
        var before = File.ReadAllText(store.FilePath);
        var off = SuperDropIdentity.Open(store, new SuperDropFixedHardwareIdentity("HW"));
        Assert.Null(off.Identity);
        Assert.Equal(before, File.ReadAllText(store.FilePath));
        // on other hardware it is a clone: the old file is kept aside and a new key stored
        var cloned = SuperDropIdentity.Open(store, new SuperDropFixedHardwareIdentity("OTHER"));
        Assert.NotNull(cloned.Identity);
        cloned.Identity!.Dispose();
        Assert.Single(Directory.GetFiles(Path.GetDirectoryName(store.FilePath)!, "identity.unreadable-*.json"));
        Assert.Equal("OTHER", store.Inspect().Hardware);

        // damaged json: exists, unreadable, no hardware to compare = off
        File.WriteAllText(store.FilePath, "{ not json");
        Assert.Null(SuperDropIdentity.Open(store, new SuperDropFixedHardwareIdentity("OTHER")).Identity);
        Assert.Equal("{ not json", File.ReadAllText(store.FilePath));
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

internal static class SuperDropIdentityTestExtensions
{
    /// <summary>The scalar of a test identity, through the only door that exists for it.</summary>
    public static byte[] PrivateScalarForTests(this SuperDropIdentity identity) => identity.ExportScalarForTests();
}
