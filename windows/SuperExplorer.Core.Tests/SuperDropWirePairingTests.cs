using System.Security.Cryptography;
using System.Text;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

/// <summary>Pairing (§14.3-§14.6) against <c>pairing.json</c> (written by the independent <c>make_pairing.py</c>) and the machine of NB7.</summary>
public class SuperDropWirePairingTests
{
    private static SuperDropId IdOf(string hex) => SuperDropId.FromBytes(Convert.FromHexString(hex));

    [Fact]
    public void EveryCodeAndCommitmentIsTheSamples()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("pairing.json", "codes"))
        {
            var i = IdOf(v.GetProperty("initiatorIDHex").GetString()!);
            var r = IdOf(v.GetProperty("responderIDHex").GetString()!);
            var ni = Convert.FromHexString(v.GetProperty("nonceInitiator").GetString()!);
            var nr = Convert.FromHexString(v.GetProperty("nonceResponder").GetString()!);
            var name = v.GetProperty("name").GetString()!;
            Assert.Equal(v.GetProperty("commitment").GetString(), Convert.ToHexStringLower(SuperDropPairCode.Commitment(i, r, ni)));
            var code = SuperDropPairCode.Code(i, r, ni, nr);
            Assert.Equal(v.GetProperty("code").GetUInt32(), code);
            Assert.Equal(v.GetProperty("display").GetString(), SuperDropPairCode.Display(code));
            var digest = SHA256.HashData([.. Encoding.ASCII.GetBytes("superdrop-pair-v1"), .. i.Bytes, .. r.Bytes, .. ni, .. nr]);
            Assert.True(v.GetProperty("digest").GetString() == Convert.ToHexStringLower(digest), name);
            count++;
        }
        Assert.Equal(6, count);
    }

    [Fact]
    public void EveryOpeningIsTheSamples()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("pairing.json", "openings"))
        {
            var commitment = Convert.FromHexString(v.GetProperty("commitment").GetString()!);
            var actual = SuperDropPairCode.Commitment(IdOf(v.GetProperty("initiatorIDHex").GetString()!), IdOf(v.GetProperty("responderIDHex").GetString()!),
                Convert.FromHexString(v.GetProperty("nonce").GetString()!));
            Assert.True(v.GetProperty("opens").GetBoolean() == actual.AsSpan().SequenceEqual(commitment), v.GetProperty("name").GetString());
            count++;
        }
        Assert.Equal(3, count);
    }

    [Fact]
    public void EveryPairingMessageIsReadOrRefusedAsTheSampleSays()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("pairing.json", "messages"))
        {
            var json = v.GetProperty("json").GetRawText();
            var decoded = SuperDropMessages.Decode(Encoding.UTF8.GetBytes(json));
            Assert.True(v.GetProperty("valid").GetBoolean() == decoded.IsOk, v.GetProperty("name").GetString());
            if (decoded.IsOk)
            {
                // compact the sample's JSON the way this writer does and compare
                var compact = System.Text.Json.JsonSerializer.Serialize(System.Text.Json.JsonDocument.Parse(json).RootElement);
                Assert.Equal(compact, SuperDropMessages.EncodeText(decoded.Message!));
            }
            count++;
        }
        Assert.Equal(13, count);
    }

    [Fact]
    public void LookalikeNamesAreTheSamples()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("pairing.json", "names"))
        {
            var a = v.GetProperty("a").GetString()!;
            var b = v.GetProperty("b").GetString()!;
            Assert.Equal(v.GetProperty("keyA").GetString(), SuperDropNameKey.Of(a));
            Assert.Equal(v.GetProperty("keyB").GetString(), SuperDropNameKey.Of(b));
            Assert.Equal(v.GetProperty("same").GetBoolean(), SuperDropNameKey.Of(a) == SuperDropNameKey.Of(b));
            count++;
        }
        Assert.Equal(8, count);
    }

    // MARK: the machine

    private static readonly SuperDropId A = IdOf("b6284402132db723daf1b9cc0d0099cdb1d1e1df");
    private static readonly SuperDropId B = IdOf("a3f8393cb5b673f698635dfaa501ecfb51224957");
    private static byte[] Nonce(byte b) => Enumerable.Repeat(b, 32).ToArray();

    private static (SuperDropPairingMachine Init, SuperDropPairingMachine Resp) Pair() =>
        (new SuperDropPairingMachine(SuperDropPairingRole.Initiator, A, B, Nonce(1)), new SuperDropPairingMachine(SuperDropPairingRole.Responder, B, A, Nonce(2)));

    private static SuperDropMessage Sent(IReadOnlyList<SuperDropPairingAction> actions) => actions.OfType<SuperDropPairingAction.Send>().Single().Message;

    /// <summary>Plays the three messages; both machines now show a code.</summary>
    private static (SuperDropPairingMachine Init, SuperDropPairingMachine Resp) ToCompare()
    {
        var (i, r) = Pair();
        var pair = Sent(i.Handle(new SuperDropPairingEvent.Start(false)));
        var nonce = Sent(r.Handle(new SuperDropPairingEvent.Received(pair)));
        var open = i.Handle(new SuperDropPairingEvent.Received(nonce));
        r.Handle(new SuperDropPairingEvent.Received(open.OfType<SuperDropPairingAction.Send>().Single().Message));
        return (i, r);
    }

    [Fact]
    public void BothSeeTheSameCodeAndAreTrustedOnlyWhenBothPress()
    {
        var (i, r) = ToCompare();
        Assert.Equal(SuperDropPairingPhase.Comparing, i.Phase);
        Assert.NotNull(i.Code);
        Assert.Equal(i.Code, r.Code);
        var yes = Sent(i.Handle(new SuperDropPairingEvent.Press(true)));
        Assert.Null(i.Result);                                             // one press is not trust
        var back = r.Handle(new SuperDropPairingEvent.Received(yes));
        Assert.Empty(back);
        Assert.Null(r.Result);
        var rYes = Sent(r.Handle(new SuperDropPairingEvent.Press(true)));
        Assert.Equal(SuperDropPairingResult.Trusted, r.Result);
        i.Handle(new SuperDropPairingEvent.Received(rYes));
        Assert.Equal(SuperDropPairingResult.Trusted, i.Result);
    }

    [Fact]
    public void ANoFromEitherSideStoresNothingAndBothEndRejected()
    {
        var (i, r) = ToCompare();
        var no = Sent(r.Handle(new SuperDropPairingEvent.Press(false)));
        Assert.Equal(SuperDropPairingResult.Rejected(true), r.Result);
        i.Handle(new SuperDropPairingEvent.Received(no));
        Assert.Equal(SuperDropPairingResult.Rejected(false), i.Result);
        Assert.Empty(i.Handle(new SuperDropPairingEvent.Press(true)));     // finished: nothing more happens
    }

    [Fact]
    public void ACommitmentThatDoesNotOpenClosesTheLine()
    {
        var (i, r) = Pair();
        var pair = Sent(i.Handle(new SuperDropPairingEvent.Start(false)));
        r.Handle(new SuperDropPairingEvent.Received(pair));
        var result = r.Handle(new SuperDropPairingEvent.Received(new SuperDropMessage.PairOpen(Convert.ToHexStringLower(Nonce(9)))));
        Assert.Equal(SuperDropPairingResult.Failed, ((SuperDropPairingAction.Finish)result.Single()).Result);
        Assert.Null(r.Code);
    }

    [Fact]
    public void AReflectedNonceIsNoAnswer()
    {
        var (i, _) = Pair();
        i.Handle(new SuperDropPairingEvent.Start(false));
        i.Handle(new SuperDropPairingEvent.Received(new SuperDropMessage.PairNonce(Convert.ToHexStringLower(Nonce(1)))));
        Assert.Equal(SuperDropPairingResult.Failed, i.Result);
    }

    [Fact]
    public void MessagesOutOfTurnOrFromTheWrongSideFail()
    {
        var (i, r) = Pair();
        i.Handle(new SuperDropPairingEvent.Received(new SuperDropMessage.PairMatch(true)));
        Assert.Equal(SuperDropPairingResult.Failed, i.Result);
        r.Handle(new SuperDropPairingEvent.Received(new SuperDropMessage.PairNonce(Convert.ToHexStringLower(Nonce(5)))));
        Assert.Equal(SuperDropPairingResult.Failed, r.Result);
        var (i2, r2) = ToCompare();
        i2.Handle(new SuperDropPairingEvent.Received(new SuperDropMessage.PairMatch(true)));
        i2.Handle(new SuperDropPairingEvent.Received(new SuperDropMessage.PairMatch(true)));   // a second answer, ever
        Assert.Equal(SuperDropPairingResult.Failed, i2.Result);
        _ = r2;
    }

    [Fact]
    public void ShortOrUpperCaseCommitsAreFailures()
    {
        var (_, r) = Pair();
        r.Handle(new SuperDropPairingEvent.Received(new SuperDropMessage.Pair("ab")));
        Assert.Equal(SuperDropPairingResult.Failed, r.Result);
    }

    [Fact]
    public void TwoMinutesWithNoResultIsATimeoutAndNothingIsTrusted()
    {
        var (i, r) = ToCompare();
        i.Handle(new SuperDropPairingEvent.Press(true));
        i.Handle(new SuperDropPairingEvent.Timeout());
        Assert.Equal(SuperDropPairingResult.TimedOut, i.Result);
        r.Handle(new SuperDropPairingEvent.Timeout());
        Assert.Equal(SuperDropPairingResult.TimedOut, r.Result);
        Assert.Equal(120, SuperDropPairCode.TimeoutSeconds);
    }

    [Fact]
    public void ThePressBeforeTheCodeExistsDoesNothing()
    {
        var (i, _) = Pair();
        i.Handle(new SuperDropPairingEvent.Start(true));
        Assert.Empty(i.Handle(new SuperDropPairingEvent.Press(true)));
        Assert.True(i.Alone);
    }
}
