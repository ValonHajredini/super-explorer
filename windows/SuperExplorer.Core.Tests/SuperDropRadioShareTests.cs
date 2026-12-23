using System.Text;
using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

/// <summary>NB14 (rule book §21) against docs/superdrop/samples/share.json (made by an independent script), plus the machine and hostile cases of the Mac tests.</summary>
public class SuperDropRadioShareTests
{
    private const string File = "share.json";
    private static byte[] H(JsonElement e, string name) => SuperDropSamples.Hex(e.GetProperty(name).GetString()!);
    private static SuperDropEcKey Key(JsonElement side, string scalar) => SuperDropEcKey.FromScalar(H(side, scalar), H(side, scalar == "identityScalar" ? "identityPublic" : "ephemeralPublic"));

    private static (JsonElement Vector, SuperDropEcKey IdI, SuperDropEcKey EpI, SuperDropEcKey IdR, SuperDropEcKey EpR) Fixed(int index = 0)
    {
        var v = SuperDropSamples.Section(File, "handshakes")[index];
        var i = v.GetProperty("initiator");
        var r = v.GetProperty("responder");
        return (v, Key(i, "identityScalar"), Key(i, "ephemeralScalar"), Key(r, "identityScalar"), Key(r, "ephemeralScalar"));
    }

    private static SuperDropId IdOf(SuperDropEcKey k) => SuperDropId.FromPublicKey(k.PublicKey)!;

    [Fact]
    public void DomainsAreTheSamplesDomains()
    {
        var d = SuperDropSamples.Load(File).GetProperty("domains");
        Assert.Equal(d.GetProperty("init").GetString(), Encoding.ASCII.GetString(SuperDropShareDomain.InitiatorSigned));
        Assert.Equal(d.GetProperty("resp").GetString(), Encoding.ASCII.GetString(SuperDropShareDomain.ResponderSigned));
        Assert.Equal(d.GetProperty("transcript").GetString(), Encoding.ASCII.GetString(SuperDropShareDomain.Transcript));
        Assert.Equal(d.GetProperty("i2r").GetString(), Encoding.ASCII.GetString(SuperDropShareDomain.ToResponder));
        Assert.Equal(d.GetProperty("r2i").GetString(), Encoding.ASCII.GetString(SuperDropShareDomain.ToInitiator));
    }

    [Fact]
    public void HandshakesMatchTheVectors()
    {
        for (var n = 0; n < 2; n++)
        {
            var (v, idI, epI, idR, epR) = Fixed(n);
            Assert.Equal(v.GetProperty("initiator").GetProperty("id").GetString(), SuperDropRadioBytes.Hex(IdOf(idI).Bytes));
            Assert.Equal(v.GetProperty("responder").GetProperty("idText").GetString(), IdOf(idR).Text);
            var initiator = new SuperDropShareInitiator(idI, IdOf(idR), epI);
            var initBody = initiator.MakeBody();
            Assert.Equal(SuperDropRadioBytes.Hex(H(v, "initBody")[..^64]), SuperDropRadioBytes.Hex(initBody[..^64]));
            // an ECDSA signature is randomised on this platform: the vector's is checked, ours is checked by the responder
            Assert.True(SuperDropEcKey.Verify(idI.PublicKey, H(v, "initSignedData"), H(v, "initSignature")));
            Assert.Equal(H(v, "initSignedData"), SuperDropShareHandshake.InitiatorSigned(IdOf(idR), epI.PublicKey));
            Assert.Equal(H(v, "respSignedData"), SuperDropShareHandshake.ResponderSigned(IdOf(idI), epI.PublicKey, epR.PublicKey));
            Assert.True(SuperDropEcKey.Verify(idR.PublicKey, H(v, "respSignedData"), H(v, "respSignature")));
            Assert.Equal(H(v, "sharedSecret"), epI.Agree(epR.PublicKey));
            Assert.Equal(H(v, "sharedSecret"), epR.Agree(epI.PublicKey));

            // the vectors' own bodies go through the real parser and key schedule
            var keys = SuperDropShareHandshake.DeriveKeys(H(v, "sharedSecret"), H(v, "initBody"), H(v, "respBody"));
            Assert.Equal(H(v, "transcriptHash"), keys.TranscriptHash);
            Assert.Equal(H(v, "keyInitiatorToResponder"), keys.ToResponder);
            Assert.Equal(H(v, "keyResponderToInitiator"), keys.ToInitiator);
            Assert.Equal(H(v, "initFrame"), SuperDropShareFrame.Encode(SuperDropShareFrame.TypeInit, H(v, "initBody")));
            Assert.Equal(H(v, "respFrame"), SuperDropShareFrame.Encode(SuperDropShareFrame.TypeResponse, H(v, "respBody")));

            // and the whole thing runs end to end with the same keys
            var responder = new SuperDropShareResponder(idR, id => id == IdOf(idI), epR);
            var (respBody, respKeys, who) = responder.Accept(initBody);
            Assert.Equal(IdOf(idI), who);
            var initKeys = initiator.Finish(respBody);
            Assert.Equal(H(v, "sharedSecret").Length, 32);
            Assert.Equal(initKeys.ToResponder, respKeys.ToResponder);
            Assert.Equal(initKeys.ToInitiator, respKeys.ToInitiator);
        }
    }

    [Fact]
    public void SealedFramesMatchTheVectors()
    {
        var (v, _, _, _, _) = Fixed();
        var keys = new SuperDropShareKeys(H(v, "keyInitiatorToResponder"), H(v, "keyResponderToInitiator"), H(v, "transcriptHash"));
        var rows = SuperDropSamples.Section(File, "sealed");
        Assert.Equal(5, rows.Count);
        foreach (var row in rows)
        {
            var i2r = row.GetProperty("direction").GetString() == "initiatorToResponder";
            var counter = (ulong)row.GetProperty("counter").GetInt32();
            var plain = H(row, "plaintext");
            var sender = new SuperDropShareSealer(i2r ? SuperDropShareSealer.Side.Initiator : SuperDropShareSealer.Side.Responder, keys, counter);
            var frame = SuperDropShareFrame.Encode(SuperDropShareFrame.TypeSealed, sender.Seal(plain));
            Assert.Equal(SuperDropRadioBytes.Hex(H(row, "frame")), SuperDropRadioBytes.Hex(frame));
            var reader = new SuperDropShareFrameReader();
            reader.Append(frame);
            var read = reader.Next()!.Value;
            var receiver = new SuperDropShareSealer(i2r ? SuperDropShareSealer.Side.Responder : SuperDropShareSealer.Side.Initiator, keys, 0, counter);
            Assert.Equal(plain, receiver.Open(read.Body));
        }
    }

    [Fact]
    public void TamperReplayReorderAndTruncationEndTheChannel()
    {
        var (v, _, _, _, _) = Fixed();
        var keys = new SuperDropShareKeys(H(v, "keyInitiatorToResponder"), H(v, "keyResponderToInitiator"), H(v, "transcriptHash"));
        var a = new SuperDropShareSealer(SuperDropShareSealer.Side.Initiator, keys);
        var b = new SuperDropShareSealer(SuperDropShareSealer.Side.Responder, keys);
        var one = a.Seal("one"u8);
        var two = a.Seal("two"u8);
        // reorder
        Assert.Throws<SuperDropShareException>(() => b.Open(two));
        Assert.Equal("one"u8.ToArray(), b.Open(one));
        // replay
        Assert.Throws<SuperDropShareException>(() => b.Open(one));
        // tamper
        var bad = (byte[])two.Clone(); bad[0] ^= 1;
        Assert.Throws<SuperDropShareException>(() => b.Open(bad));
        Assert.Equal("two"u8.ToArray(), b.Open(two));
        // truncation
        Assert.Throws<SuperDropShareException>(() => b.Open(a.Seal("three"u8)[..^1]));
        // a frame that was sealed for the other direction does not open
        var back = b.Seal("x"u8);
        Assert.Throws<SuperDropShareException>(() => b.Open(back));
        // too short to hold a tag
        Assert.Throws<SuperDropShareException>(() => b.Open(new byte[5]));
    }

    [Fact]
    public void AWrongIdentityInTheHandshakeIsRefused()
    {
        var (_, idI, epI, idR, epR) = Fixed();
        var stranger = SuperDropEcKey.Generate();
        // the responder is not the computer the initiator expected
        var initiator = new SuperDropShareInitiator(idI, IdOf(stranger), epI);
        var responder = new SuperDropShareResponder(idR, _ => true, epR);
        var body = initiator.MakeBody();
        // the initiator signed the ID it expected, so the real responder cannot verify it
        Assert.Equal(SuperDropShareError.BadSignature, Assert.Throws<SuperDropShareException>(() => responder.Accept(body)).Error);
        // an answer from another computer than the expected one
        var ok = new SuperDropShareInitiator(idI, IdOf(idR), epI);
        var okBody = ok.MakeBody();
        var other = new SuperDropShareResponder(stranger, _ => true, SuperDropEcKey.Generate());
        // the stranger will not accept either (the initiator signed for idR)
        Assert.Throws<SuperDropShareException>(() => other.Accept(okBody));
        // an untrusted initiator is not answered at all
        var closed = new SuperDropShareResponder(idR, _ => false, epR);
        Assert.Equal(SuperDropShareError.NotTrusted, Assert.Throws<SuperDropShareException>(() => closed.Accept(okBody)).Error);
        // an answer whose key hashes to another ID is "wrong computer" before anything else
        var forged = new SuperDropShareResponder(stranger, _ => true, SuperDropEcKey.Generate());
        var strangerInitiator = new SuperDropShareInitiator(idI, IdOf(stranger), SuperDropEcKey.Generate());
        var (answer, _, _) = forged.Accept(strangerInitiator.MakeBody());
        var expectsReal = new SuperDropShareInitiator(idI, IdOf(idR), SuperDropEcKey.Generate());
        expectsReal.MakeBody();
        Assert.Equal(SuperDropShareError.WrongComputer, Assert.Throws<SuperDropShareException>(() => expectsReal.Finish(answer)).Error);
    }

    [Fact]
    public void TheChannelRunsEndToEndAndRefusesFlood()
    {
        var a = SuperDropEcKey.Generate();
        var b = SuperDropEcKey.Generate();
        var initiator = new SuperDropShareChannel(a, IdOf(b));
        var responder = new SuperDropShareChannel(b, id => id == IdOf(a));
        var hello = initiator.Start();
        var o1 = responder.Receive(hello[0]);
        Assert.Single(o1.Frames);
        var o2 = initiator.Receive(o1.Frames[0]);
        Assert.Equal(IdOf(b), o2.Established);
        Assert.True(initiator.IsEstablished);
        var sent = initiator.Send("hello"u8.ToArray());
        var o3 = responder.Receive(sent);
        Assert.Equal("hello"u8.ToArray(), Assert.Single(o3.Plain));

        // a flood before the handshake: more than 256 bytes are never kept
        var silent = new SuperDropShareChannel(b, _ => true);
        Assert.Throws<SuperDropShareException>(() => silent.Receive(new byte[300]));
        Assert.NotNull(silent.Failure);
        Assert.Throws<SuperDropShareException>(() => silent.Receive(new byte[1]));
        // a frame that claims more than the limit
        var huge = new SuperDropShareChannel(b, _ => true);
        Assert.Throws<SuperDropShareException>(() => huge.Receive([0x00, 0x10, 0x00, 0x05, 0x01]));
    }

    [Fact]
    public void ThePairingVectorMatches()
    {
        var p = SuperDropSamples.Load(File).GetProperty("pairing");
        var idI = SuperDropId.FromBytes(H(p, "initiatorIDHex"))!;
        var idR = SuperDropId.FromBytes(H(p, "responderIDHex"))!;
        var (commitment, display) = SharePairingMachine.Vector(idI, idR, H(p, "nonceInitiator"), H(p, "nonceResponder"));
        Assert.Equal(p.GetProperty("commitment").GetString(), SuperDropRadioBytes.Hex(commitment));
        Assert.Equal(p.GetProperty("display").GetString(), display);
    }

    [Fact]
    public void WifiMessagesMatchTheVectors()
    {
        var (v, _, _, _, _) = Fixed();
        var keys = new SuperDropShareKeys(H(v, "keyInitiatorToResponder"), H(v, "keyResponderToInitiator"), H(v, "transcriptHash"));
        var rows = SuperDropSamples.Section(File, "wifiMessages");
        Assert.Equal(4, rows.Count);
        foreach (var row in rows)
        {
            var security = row.GetProperty("security").GetString() == "open" ? SuperDropWifiSecurity.Open : SuperDropWifiSecurity.Personal;
            var offer = new SuperDropWifiOffer(row.GetProperty("ssid").GetString()!, security, row.GetProperty("portal").GetBoolean());
            var secret = new SuperDropWifiSecret(row.GetProperty("password").GetString()!);
            var bytes = SuperDropShareMessages.Encode(new SuperDropSharePlain.Secret(new SuperDropWifiPayload(offer, secret)));
            Assert.Equal(SuperDropRadioBytes.Hex(H(row, "message")), SuperDropRadioBytes.Hex(bytes));
            var back = (SuperDropSharePlain.Secret)SuperDropShareMessages.Decode(bytes)!;
            Assert.Equal(offer, back.Payload.Offer);
            Assert.Equal(row.GetProperty("password").GetString(), back.Payload.Secret.WithText(t => t));
            // the vector's frame is this message sealed at some small counter of the sharer's direction (the same counter for all four)
            var found = false;
            for (ulong counter = 0; counter < 8 && !found; counter++)
            {
                var frame = SuperDropShareFrame.Encode(SuperDropShareFrame.TypeSealed, new SuperDropShareSealer(SuperDropShareSealer.Side.Initiator, keys, counter).Seal(bytes));
                found = SuperDropRadioBytes.Hex(frame) == SuperDropRadioBytes.Hex(H(row, "frame"));
            }
            Assert.True(found);
        }
    }

    [Fact]
    public void OfferAndAnswersAreByteExact()
    {
        var rows = SuperDropSamples.Section(File, "sealed");
        var offer = Encoding.UTF8.GetString(H(rows[0], "plaintext"));
        Assert.Equal(offer, Encoding.UTF8.GetString(SuperDropShareMessages.Encode(new SuperDropSharePlain.Offer(new SuperDropWifiOffer("Home-Fixture", SuperDropWifiSecurity.Personal)))));
        Assert.Equal("{\"t\":\"wifiack\"}", Encoding.UTF8.GetString(SuperDropShareMessages.Encode(new SuperDropSharePlain.Ack())));
        Assert.Equal("{\"t\":\"wifijoined\",\"ok\":true}", Encoding.UTF8.GetString(SuperDropShareMessages.Encode(new SuperDropSharePlain.Joined(null))));
        Assert.Equal("{\"t\":\"wifijoined\",\"ok\":false,\"why\":\"wrongPassword\"}", Encoding.UTF8.GetString(SuperDropShareMessages.Encode(new SuperDropSharePlain.Joined(SuperDropWifiJoinFailure.WrongPassword))));
        foreach (var row in rows)
        {
            var plain = H(row, "plaintext");
            if (plain[0] != '{') continue;
            // {"t":"ping"} is the vectors' stand-in for a message of no kind; every real one reads back
            Assert.Equal(Encoding.UTF8.GetString(plain).Contains("ping"), SuperDropShareMessages.Decode(plain) is null);
        }
    }

    [Fact]
    public void BadMessagesAreRefused()
    {
        Assert.Null(SuperDropShareMessages.Decode([]));
        Assert.Null(SuperDropShareMessages.Decode("nope"u8));
        Assert.Null(SuperDropShareMessages.Decode("{\"t\":\"wifioffer\",\"v\":2,\"ssid\":\"a\",\"sec\":\"open\"}"u8));
        Assert.Null(SuperDropShareMessages.Decode("{\"t\":\"wifioffer\",\"v\":1,\"ssid\":\"a\",\"sec\":\"enterprise\"}"u8));
        Assert.Null(SuperDropShareMessages.Decode([1, 2, 0, 3, (byte)'a']));              // truncated secret
        Assert.Null(SuperDropShareMessages.Decode([1, 1, 0, 1, (byte)'a', 0, 9, 1]));     // password length lies
        Assert.Null(SuperDropShareMessages.Decode([1, 1, 4, 1, (byte)'a', 0, 0]));        // unknown flag
    }

    [Fact]
    public void PasswordAndNameShapes()
    {
        foreach (var row in SuperDropSamples.Section(File, "passwordCases"))
            Assert.Equal(row.GetProperty("ok").GetBoolean(), SuperDropShareRules.PasswordIssue(row.GetProperty("password").GetString()!) is null);
        foreach (var row in SuperDropSamples.Section(File, "ssidCases"))
            Assert.Equal(row.GetProperty("ok").GetBoolean(), SuperDropShareRules.SsidIssue(row.GetProperty("ssid").GetString()!) is null);
    }

    [Fact]
    public void SecurityKindsMatchTheVectors()
    {
        var rows = SuperDropSamples.Section(File, "securityCases");
        Assert.Equal(17, rows.Count);
        foreach (var row in rows)
            Assert.Equal(row.GetProperty("kind").GetString(), SuperDropWifiKinds.ClassifyCwSecurity(row.GetProperty("cwSecurity").GetInt64()).Word());
        Assert.Equal(SuperDropWifiKind.Personal, SuperDropWifiKinds.ClassifyDot11(7, 4));
        Assert.Equal(SuperDropWifiKind.Personal, SuperDropWifiKinds.ClassifyDot11(9, 4));
        Assert.Equal(SuperDropWifiKind.Enterprise, SuperDropWifiKinds.ClassifyDot11(6, 4));
        Assert.Equal(SuperDropWifiKind.Unsupported, SuperDropWifiKinds.ClassifyDot11(2, 1));
        Assert.Equal(SuperDropWifiKind.Unsupported, SuperDropWifiKinds.ClassifyDot11(1, 5));
        Assert.Equal(SuperDropWifiKind.Open, SuperDropWifiKinds.ClassifyDot11(1, 0));
        Assert.Equal(SuperDropWifiKind.Unknown, SuperDropWifiKinds.ClassifyDot11(99, 0));
    }

    [Fact]
    public void ThePasswordNeverPrintsOrSerialises()
    {
        var secret = new SuperDropWifiSecret("correct horse battery");
        Assert.DoesNotContain("horse", secret.ToString());
        Assert.DoesNotContain("horse", JsonSerializer.Serialize(secret));
        Assert.DoesNotContain("horse", JsonSerializer.Serialize(new SuperDropWifiPayload(new SuperDropWifiOffer("x", SuperDropWifiSecurity.Personal), secret)));
        Assert.DoesNotContain("horse", new SuperDropShareException(SuperDropShareError.BadMessage).Message);
        secret.Wipe();
        Assert.True(secret.IsEmpty);
        Assert.Equal(0, secret.WithBytes(b => b.Length));
    }

    // The machine

    private sealed class Pair
    {
        public readonly SuperDropShareMachine Sharer, Joiner;
        public readonly SuperDropWifiSecret Secret = new("correct horse battery");
        public readonly List<SuperDropShareAction> SharerSaw = [], JoinerSaw = [];
        public readonly List<SuperDropSharePlain> Wire = [];
        public string? JoinedWith;
        private readonly Queue<(bool ToJoiner, SuperDropSharePlain Message)> _queue = new();

        public Pair(bool open = false)
        {
            var a = SuperDropEcKey.Generate();
            var b = SuperDropEcKey.Generate();
            var offer = new SuperDropWifiOffer("Home-Fixture", open ? SuperDropWifiSecurity.Open : SuperDropWifiSecurity.Personal);
            Sharer = new SuperDropShareMachine(offer, open ? new SuperDropWifiSecret([]) : Secret, IdOf(a), IdOf(b));
            Joiner = new SuperDropShareMachine(IdOf(b), IdOf(a));
        }

        public void Feed(SuperDropShareMachine machine, SuperDropShareEvent e)
        {
            var toJoiner = machine == Sharer;
            foreach (var action in machine.Handle(e))
            {
                (toJoiner ? SharerSaw : JoinerSaw).Add(action);
                if (action is SuperDropShareAction.Join j) JoinedWith = j.Payload.Secret.WithText(t => t);
                if (action is SuperDropShareAction.Send s) { Wire.Add(s.Message); _queue.Enqueue((toJoiner, s.Message)); }
            }
        }

        public void Pump()
        {
            while (_queue.Count > 0)
            {
                var (toJoiner, message) = _queue.Dequeue();
                Feed(toJoiner ? Joiner : Sharer, new SuperDropShareEvent.Received(message));
            }
        }

        public bool PasswordOnWire => Wire.Any(m => m is SuperDropSharePlain.Secret);
    }

    [Fact]
    public void ThePasswordLeavesOnlyAfterBothPressed()
    {
        var p = new Pair();
        p.Feed(p.Sharer, new SuperDropShareEvent.Start());
        p.Pump();
        Assert.NotNull(p.Sharer.Code);
        Assert.Equal(p.Sharer.Code, p.Joiner.Code);
        Assert.False(p.PasswordOnWire);
        // only the sharer presses
        p.Feed(p.Sharer, new SuperDropShareEvent.Press(true));
        p.Pump();
        Assert.False(p.PasswordOnWire);
        Assert.False(p.Sharer.PasswordWritten);
        // the joiner presses
        p.Feed(p.Joiner, new SuperDropShareEvent.Press(true));
        p.Pump();
        Assert.True(p.PasswordOnWire);
        Assert.Equal(SuperDropShareMachine.Phases.AwaitJoin, p.Joiner.Phase);
        Assert.Equal("correct horse battery", p.JoinedWith);
        p.Feed(p.Joiner, new SuperDropShareEvent.JoinResult(null));
        p.Pump();
        Assert.Equal(SuperDropShareOutcome.OutcomeKind.Joined, p.Sharer.Outcome!.Kind);
        Assert.Equal(SuperDropShareOutcome.OutcomeKind.Joined, p.Joiner.Outcome!.Kind);
        Assert.True(p.Sharer.Outcome.PasswordSent);
        Assert.True(p.Secret.IsEmpty);   // wiped
    }

    [Fact]
    public void NoPasswordWhenEitherSideSaysNoOrTheCodeIsWrong()
    {
        foreach (var who in new[] { 0, 1 })
        {
            var p = new Pair();
            p.Feed(p.Sharer, new SuperDropShareEvent.Start());
            p.Pump();
            p.Feed(who == 0 ? p.Sharer : p.Joiner, new SuperDropShareEvent.Press(false));
            p.Feed(who == 0 ? p.Joiner : p.Sharer, new SuperDropShareEvent.Press(true));
            p.Pump();
            Assert.False(p.PasswordOnWire);
            Assert.False(p.Sharer.Outcome!.PasswordSent);
            Assert.Equal(SuperDropShareOutcome.OutcomeKind.NotSent, p.Sharer.Outcome.Kind);
        }
        // a nonce that does not open the commitment
        var q = new Pair();
        q.Feed(q.Sharer, new SuperDropShareEvent.Start());
        q.Feed(q.Joiner, new SuperDropShareEvent.Received(q.Wire[0]));
        q.Feed(q.Joiner, new SuperDropShareEvent.Received(q.Wire[1]));
        var commit = (SuperDropSharePlain.Pair)q.Wire.Last(m => m is SuperDropSharePlain.Pair);
        Assert.NotNull(commit);
        q.Feed(q.Joiner, new SuperDropShareEvent.Received(new SuperDropSharePlain.Pair(new SharePairMessage.Open(new string('a', 64)))));
        Assert.Equal(SuperDropShareOutcome.NotSentReason.PairingFailed, q.Joiner.Outcome!.Reason);
    }

    [Fact]
    public void TimeoutBreakAndOrderViolationsNeverSendThePassword()
    {
        var p = new Pair();
        p.Feed(p.Sharer, new SuperDropShareEvent.Start());
        p.Pump();
        p.Feed(p.Sharer, new SuperDropShareEvent.Timeout());
        Assert.Equal(SuperDropShareOutcome.NotSentReason.TimedOut, p.Sharer.Outcome!.Reason);
        Assert.False(p.PasswordOnWire);

        var b = new Pair();
        b.Feed(b.Sharer, new SuperDropShareEvent.Start());
        b.Pump();
        b.Feed(b.Sharer, new SuperDropShareEvent.Closed());
        Assert.Equal(SuperDropShareOutcome.NotSentReason.ChannelBroken, b.Sharer.Outcome!.Reason);
        Assert.False(b.PasswordOnWire);

        // a joiner asked for a password out of turn, a secret nobody waited for, a sharer that is sent an offer
        var j = new Pair();
        j.Feed(j.Joiner, new SuperDropShareEvent.Received(new SuperDropSharePlain.Secret(new SuperDropWifiPayload(new SuperDropWifiOffer("Home-Fixture", SuperDropWifiSecurity.Personal), new SuperDropWifiSecret("correct horse battery")))));
        Assert.Equal(SuperDropShareOutcome.NotSentReason.ProtocolError, j.Joiner.Outcome!.Reason);
        Assert.DoesNotContain(j.JoinerSaw, a => a is SuperDropShareAction.Join);
        var s = new Pair();
        s.Feed(s.Sharer, new SuperDropShareEvent.Start());
        s.Feed(s.Sharer, new SuperDropShareEvent.Received(new SuperDropSharePlain.Offer(new SuperDropWifiOffer("x", SuperDropWifiSecurity.Open))));
        Assert.Equal(SuperDropShareOutcome.NotSentReason.ProtocolError, s.Sharer.Outcome!.Reason);
        Assert.False(s.PasswordOnWire);
        // a press before the code exists does nothing
        var early = new Pair();
        early.Feed(early.Sharer, new SuperDropShareEvent.Start());
        early.Feed(early.Sharer, new SuperDropShareEvent.Press(true));
        Assert.False(early.PasswordOnWire);
    }

    [Fact]
    public void AJoinThatFailsIsToldAndAPasswordThatWasWrittenIsNeverCalledUnsent()
    {
        var p = new Pair();
        p.Feed(p.Sharer, new SuperDropShareEvent.Start());
        p.Pump();
        p.Feed(p.Sharer, new SuperDropShareEvent.Press(true));
        p.Feed(p.Joiner, new SuperDropShareEvent.Press(true));
        p.Pump();
        p.Feed(p.Joiner, new SuperDropShareEvent.JoinResult(SuperDropWifiJoinFailure.WrongPassword));
        p.Pump();
        Assert.Equal(SuperDropWifiJoinFailure.WrongPassword, p.Sharer.Outcome!.Failure);
        Assert.Equal(SuperDropShareOutcome.OutcomeKind.JoinFailed, p.Joiner.Outcome!.Kind);

        var q = new Pair();
        q.Feed(q.Sharer, new SuperDropShareEvent.Start());
        q.Pump();
        q.Feed(q.Sharer, new SuperDropShareEvent.Press(true));
        q.Feed(q.Joiner, new SuperDropShareEvent.Press(true));
        q.Pump();
        // the secret was written and the line breaks before an answer
        q.Feed(q.Sharer, new SuperDropShareEvent.Received(new SuperDropSharePlain.Offer(new SuperDropWifiOffer("x", SuperDropWifiSecurity.Open))));
        Assert.True(q.Sharer.Outcome!.PasswordSent);
        var r = new Pair();
        r.Feed(r.Sharer, new SuperDropShareEvent.Start());
        r.Pump();
        r.Feed(r.Sharer, new SuperDropShareEvent.Press(true));
        r.Feed(r.Joiner, new SuperDropShareEvent.Press(true));
        r.Pump(); r.Wire.Clear();
        r.Feed(r.Sharer, new SuperDropShareEvent.Closed());
        Assert.Equal(SuperDropShareOutcome.OutcomeKind.SentUnconfirmed, r.Sharer.Outcome!.Kind);
    }

    [Fact]
    public void ABadPasswordShapeOrAnotherNetworkIsRefusedByTheJoiner()
    {
        var p = new Pair();
        p.Feed(p.Sharer, new SuperDropShareEvent.Start());
        p.Pump();
        p.Feed(p.Sharer, new SuperDropShareEvent.Press(true));
        p.Feed(p.Joiner, new SuperDropShareEvent.Press(true));
        p.Pump();
        p.Feed(p.Joiner, new SuperDropShareEvent.JoinResult(null));
        var bad = new Pair();
        bad.Feed(bad.Joiner, new SuperDropShareEvent.Received(new SuperDropSharePlain.Offer(new SuperDropWifiOffer("Home-Fixture", SuperDropWifiSecurity.Personal))));
        Assert.Equal(SuperDropShareMachine.Phases.Pairing, bad.Joiner.Phase);
        var ssidBad = new Pair();
        ssidBad.Feed(ssidBad.Joiner, new SuperDropShareEvent.Received(new SuperDropSharePlain.Offer(new SuperDropWifiOffer("", SuperDropWifiSecurity.Open))));
        Assert.Equal(SuperDropShareOutcome.NotSentReason.ProtocolError, ssidBad.Joiner.Outcome!.Reason);
    }

    [Fact]
    public void AnOpenNetworkSharesOnlyItsName()
    {
        var p = new Pair(open: true);
        p.Feed(p.Sharer, new SuperDropShareEvent.Start());
        p.Pump();
        p.Feed(p.Sharer, new SuperDropShareEvent.Press(true));
        p.Feed(p.Joiner, new SuperDropShareEvent.Press(true));
        p.Pump();
        Assert.True(p.PasswordOnWire);
        Assert.Equal("", p.JoinedWith);
    }
}
