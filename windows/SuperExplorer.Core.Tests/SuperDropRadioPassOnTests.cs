using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

/// <summary>NB16 (rule book §23) against docs/superdrop/samples/passon.json, plus the hostile cases of the Mac tests.</summary>
public class SuperDropRadioPassOnTests
{
    private const string File = "passon.json";
    private static byte[] H(JsonElement e, string name) => SuperDropSamples.Hex(e.GetProperty(name).GetString()!);
    private static string Hx(byte[] b) => SuperDropRadioBytes.Hex(b);
    private static DateTimeOffset At(double unix) => DateTimeOffset.FromUnixTimeMilliseconds((long)(unix * 1000));

    private static SuperDropEcKey Identity(JsonElement e, string who) => SuperDropEcKey.FromScalar(H(e, who + "IdentityScalar"), H(e, who + "Public"));
    private static SuperDropEcKey Ephemeral(JsonElement e) => SuperDropEcKey.FromScalar(H(e, "ephemeralScalar"), H(e, "ephemeralPublic"));

    private static SuperDropPassOnEnvelope Rebuild(JsonElement e)
    {
        var sender = Identity(e, "sender");
        var r = SuperDropPassOnMessage.Make(
            (byte)e.GetProperty("type").GetInt32(), H(e, "number"), H(e, "unsigned"), (uint)e.GetProperty("sent").GetInt64(), H(e, "to"),
            H(e, "recipientPublic"), sender, (byte)e.GetProperty("hops").GetInt32(), H(e, "signature"), Ephemeral(e));
        Assert.True(r.IsSuccess, r.Error?.ToString());
        return r.Value!;
    }

    [Fact]
    public void ConstantsAreTheSamplesConstants()
    {
        var c = SuperDropSamples.Load(File).GetProperty("constants");
        Assert.Equal(c.GetProperty("version").GetInt32(), SuperDropPassOn.Version);
        Assert.Equal(c.GetProperty("maxEnvelope").GetInt32(), SuperDropPassOn.MaxEnvelopeBytes);
        Assert.Equal(c.GetProperty("header").GetInt32(), SuperDropPassOn.HeaderBytes);
        Assert.Equal(c.GetProperty("sealOverhead").GetInt32(), SuperDropPassOn.SealOverhead);
        Assert.Equal(c.GetProperty("maxInner").GetInt32(), SuperDropPassOn.MaxInnerBytes);
        Assert.Equal(c.GetProperty("initialHops").GetInt32(), SuperDropPassOn.InitialHops);
        Assert.Equal(c.GetProperty("lifetime").GetInt32(), SuperDropPassOn.Lifetime);
        Assert.Equal(c.GetProperty("skew").GetInt32(), SuperDropPassOn.Skew);
    }

    [Fact]
    public void EnvelopesMatchTheVectorsByteForByte()
    {
        var rows = SuperDropSamples.Section(File, "envelopes");
        Assert.Equal(5, rows.Count);
        foreach (var e in rows)
        {
            var name = e.GetProperty("name").GetString();
            var envelope = Rebuild(e);
            Assert.Equal(e.GetProperty("envelopeLength").GetInt32(), envelope.Bytes.Length);
            Assert.Equal(Hx(H(e, "envelope")), Hx(envelope.Bytes));
            Assert.Equal(e.GetProperty("sealedLength").GetInt32(), envelope.Sealed.Length);

            // the key schedule, as the vectors name its pieces
            var recipient = Identity(e, "recipient");
            var shared = recipient.Agree(H(e, "ephemeralPublic"));
            Assert.Equal(Hx(H(e, "sharedX")), Hx(shared));
            Assert.Equal(Hx(H(e, "salt")), Hx(System.Security.Cryptography.SHA256.HashData(SuperDropRadioBytes.Join(SuperDropRadioBytes.Ascii("superdrop-passon-v1 salt"), H(e, "ephemeralPublic"), H(e, "recipientPublic")))));
            var (key, nonce) = SuperDropPassOnSeal.Material(shared, H(e, "ephemeralPublic"), H(e, "recipientPublic"));
            Assert.Equal(Hx(H(e, "key")), Hx(key));
            Assert.Equal(Hx(H(e, "nonce")), Hx(nonce));
            Assert.Equal(Hx(H(e, "aad")), Hx(envelope.Header.Authenticated));

            // the recipient opens it and the signature, made by the independent script, verifies
            var now = At(e.GetProperty("sent").GetInt64() + 2);
            var opened = SuperDropPassOnMessage.Open(Parse(H(e, "envelope")), recipient, now);
            Assert.True(opened.IsSuccess, name + " " + opened.Error);
            Assert.Equal(Hx(H(e, "unsigned")), Hx(opened.Value!.Unsigned));
            Assert.Equal(Hx(H(e, "senderPublic")), Hx(opened.Value.SenderKey));
            Assert.Equal(e.GetProperty("senderID").GetString(), opened.Value.Sender.Text);
            Assert.True(SuperDropEcKey.Verify(H(e, "senderPublic"), H(e, "signedBytes"), H(e, "signature")));
            Assert.Equal(Hx(H(e, "signedBytes")), Hx(SuperDropPassOnMessage.SignedBytes((byte)e.GetProperty("type").GetInt32(), H(e, "number"), recipient is { } ? SuperDropId.FromPublicKey(recipient.PublicKey)! : default!, H(e, "unsigned"))));
        }
    }

    private static SuperDropPassOnEnvelope Parse(byte[] bytes)
    {
        var r = SuperDropPassOnEnvelope.Parse(bytes);
        Assert.True(r.IsSuccess, r.Error?.ToString());
        return r.Value!;
    }

    [Fact]
    public void InnerMessagesReadBack()
    {
        foreach (var e in SuperDropSamples.Section(File, "envelopes"))
        {
            var unsigned = H(e, "unsigned");
            if (e.GetProperty("type").GetInt32() == 1)
            {
                var q = SuperDropPassOnQuestion.Parse(unsigned);
                Assert.NotNull(q);
                Assert.Equal(Hx(unsigned), Hx(q!.Unsigned()!));
            }
            else
            {
                var a = SuperDropPassOnAnswer.Parse(unsigned);
                Assert.NotNull(a);
                Assert.Equal(Hx(unsigned), Hx(a!.Unsigned()!));
            }
        }
    }

    [Fact]
    public void AfterTwoPassesTheHopsAreZero()
    {
        var row = SuperDropSamples.Load(File).GetProperty("afterTwoPasses");
        var e = SuperDropSamples.Section(File, "envelopes")[0];
        var envelope = Parse(H(e, "envelope"));
        var once = envelope.Passed()!;
        var twice = once.Passed()!;
        Assert.Equal(row.GetProperty("hops").GetInt32(), (int)twice.Header.Hops);
        Assert.Equal(Hx(H(row, "envelope")), Hx(twice.Bytes));
        Assert.Null(twice.Passed());
        // the recipient still opens an envelope whose hops ran out: they are not authenticated
        Assert.True(SuperDropPassOnMessage.Open(twice, Identity(e, "recipient"), At(e.GetProperty("sent").GetInt64())).IsSuccess);
    }

    [Fact]
    public void WhoIsNearMessagesParseAndEncodeBack()
    {
        foreach (var row in SuperDropSamples.Section(File, "whoIsNear"))
        {
            var bytes = H(row, "message");
            var m = SuperDropWhoIsNear.Parse(bytes);
            Assert.NotNull(m);
            Assert.Equal(Hx(bytes), Hx(SuperDropWhoIsNear.Encode(m!)!));
        }
        // limits: header only, too many, age over the limit, trailing byte
        Assert.NotNull(SuperDropWhoIsNear.Parse(SuperDropWhoIsNear.Encode(new(new byte[12], []))!));
        Assert.Null(SuperDropWhoIsNear.Encode(new(new byte[12], Enumerable.Range(0, 25).Select(_ => new SuperDropWhoIsNear.Entry(new byte[12], new byte[12], 5, 0)).ToList())));
        Assert.Null(SuperDropWhoIsNear.Encode(new(new byte[12], [new SuperDropWhoIsNear.Entry(new byte[12], new byte[12], 5, 3)])));
        Assert.Null(SuperDropWhoIsNear.Parse([.. SuperDropWhoIsNear.Encode(new(new byte[12], []))!, 0]));
    }

    [Fact]
    public void TheRelayDecidesAsTheVectorsSay()
    {
        var rows = SuperDropSamples.Section(File, "relayCases");
        Assert.Equal(12, rows.Count);
        foreach (var row in rows)
        {
            var relay = new SuperDropPassOnRelay();
            var seen = row.GetProperty("seen").EnumerateArray().Select(x => SuperDropSamples.Hex(x.GetString()!)).ToList();
            var now = At(row.GetProperty("now").GetInt64());
            foreach (var n in seen) relay.Seen.Insert(n, now);
            var mine = row.GetProperty("mine").EnumerateArray().Select(x => x.GetString()!).ToHashSet();
            var got = relay.Decide(H(row, "envelope"), now, mine, row.GetProperty("passes").GetBoolean(), row.GetProperty("nobody").GetBoolean());
            Assert.Equal(row.GetProperty("expected").GetString(), got.Word);
            if (got is SuperDropPassOnDecision.Pass pass) Assert.Equal(1, pass.Envelope.Header.Hops);
        }
    }

    [Fact]
    public void ARelayNeverOpensAForeignEnvelope()
    {
        // a sealed part of pure garbage is passed on as it is: the relay reads only the header
        var e = SuperDropSamples.Section(File, "envelopes")[0];
        var bytes = H(e, "envelope");
        for (var i = 37; i < bytes.Length; i++) bytes[i] ^= 0x5a;
        var relay = new SuperDropPassOnRelay();
        var decision = relay.Decide(bytes, At(1800000010), new HashSet<string> { "00" }, true);
        var pass = Assert.IsType<SuperDropPassOnDecision.Pass>(decision);
        Assert.Equal(Hx(bytes[37..]), Hx(pass.Envelope.Sealed));
        // and the code path of Decide has no key anywhere in its signature
        Assert.DoesNotContain(typeof(SuperDropPassOnRelay).GetMethod("Decide")!.GetParameters(), p => typeof(ISuperDropEcdhKey).IsAssignableFrom(p.ParameterType));
    }

    [Fact]
    public void TheHopLimitHolds()
    {
        var e = SuperDropSamples.Section(File, "envelopes")[0];
        var envelope = Parse(H(e, "envelope"));
        var path = new List<SuperDropPassOnEnvelope> { envelope };
        // three computers pass it (hops 2 → 1 → 0) and the next may only open it
        var current = envelope;
        var passes = 0;
        var now = At(1800000010);
        while (true)
        {
            var relay = new SuperDropPassOnRelay();
            var d = relay.Decide(current.Bytes, now, new HashSet<string>(), true);
            if (d is not SuperDropPassOnDecision.Pass p) { Assert.Equal("noHopsLeft", d.Word); break; }
            current = p.Envelope;
            passes++;
            Assert.True(passes <= SuperDropPassOn.MaxSteps);
        }
        Assert.Equal(2, passes);
        // a header that claims more hops than the start is malformed
        var bad = H(e, "envelope"); bad[18] = 9;
        Assert.False(SuperDropPassOnEnvelope.Parse(bad).IsSuccess);
    }

    [Fact]
    public void RatesCapEachRecipientAndTheTotal()
    {
        var e = SuperDropSamples.Section(File, "envelopes")[0];
        var relay = new SuperDropPassOnRelay();
        var now = At(1800000010);
        var results = new List<string>();
        for (var i = 0; i < 8; i++)
        {
            var bytes = H(e, "envelope");
            bytes[2 + 15] = (byte)i;   // a new message number each time
            results.Add(relay.Decide(bytes, now, new HashSet<string>(), true).Word);
        }
        Assert.Equal(6, results.Count(w => w == "pass"));
        Assert.Equal(2, results.Count(w => w == "rateLimited"));
        // a minute later the window has moved on
        var later = H(e, "envelope"); later[17] = 99;
        Assert.Equal("expired", relay.Decide(later, At(1800000010 + 61), new HashSet<string>(), true).Word);
        var rate = new SuperDropPassOnRate();
        for (var i = 0; i < 30; i++) Assert.True(rate.Allow("k" + i, now));
        Assert.False(rate.Allow("another", now));
        Assert.True(rate.Allow("another", now + TimeSpan.FromSeconds(61)));
    }

    [Fact]
    public void TheSeenSetIsBoundedAndExpires()
    {
        var set = new SuperDropPassOnNumbers(SuperDropPassOnLimits.SeenCapacity, SuperDropPassOnLimits.SeenSeconds);
        var now = At(1_800_000_000);
        for (var i = 0; i < 600; i++) Assert.True(set.Insert(BitConverter.GetBytes(i), now));
        Assert.Equal(SuperDropPassOnLimits.SeenCapacity, set.Count);
        Assert.False(set.Insert(BitConverter.GetBytes(599), now));
        Assert.True(set.Insert(BitConverter.GetBytes(0), now));   // the oldest went
        Assert.True(set.Insert(BitConverter.GetBytes(599), now + TimeSpan.FromSeconds(61)));
    }

    [Fact]
    public void TamperingAndTheWrongRecipientNeverOpen()
    {
        var e = SuperDropSamples.Section(File, "envelopes")[0];
        var recipient = Identity(e, "recipient");
        var now = At(e.GetProperty("sent").GetInt64() + 1);
        var good = H(e, "envelope");
        foreach (var at in new[] { 2, 18, 20, 30, 40, 100, good.Length - 1 })
        {
            var t = (byte[])good.Clone(); t[at] ^= 1;
            var parsed = SuperDropPassOnEnvelope.Parse(t);
            if (!parsed.IsSuccess) continue;
            var o = SuperDropPassOnMessage.Open(parsed.Value!, recipient, now);
            if (at == 18) Assert.True(o.IsSuccess);   // the hops are the one thing that is not authenticated
            else Assert.False(o.IsSuccess);
        }
        var other = SuperDropEcKey.Generate();
        Assert.Equal(SuperDropPassOnError.DecryptFailed, SuperDropPassOnMessage.Open(Parse(good), other, now).Error);
        // the signature must be the key inside, and the expected sender must match
        Assert.Equal(SuperDropPassOnError.WrongSender, SuperDropPassOnMessage.Open(Parse(good), recipient, now, SuperDropId.FromPublicKey(other.PublicKey)).Error);
        // too large, malformed
        Assert.Equal(SuperDropPassOnError.TooLarge, SuperDropPassOnEnvelope.Parse(new byte[2049]).Error);
        Assert.Equal(SuperDropPassOnError.Malformed, SuperDropPassOnEnvelope.Parse(good[..^1]).Error);
        Assert.Equal(SuperDropPassOnError.BadVersion, SuperDropPassOnEnvelope.Parse([.. new byte[] { 9 }, .. good[1..]]).Error);
    }

    [Fact]
    public void TimeIsCheckedOnOpen()
    {
        var e = SuperDropSamples.Section(File, "envelopes")[0];
        var recipient = Identity(e, "recipient");
        var env = Parse(H(e, "envelope"));
        var sent = e.GetProperty("sent").GetInt64();
        Assert.Equal(SuperDropPassOnError.FromTheFuture, SuperDropPassOnMessage.Open(env, recipient, At(sent - 6)).Error);
        Assert.True(SuperDropPassOnMessage.Open(env, recipient, At(sent - 5)).IsSuccess);
        Assert.True(SuperDropPassOnMessage.Open(env, recipient, At(sent + 30)).IsSuccess);
        Assert.Equal(SuperDropPassOnError.Expired, SuperDropPassOnMessage.Open(env, recipient, At(sent + 31)).Error);
    }

    [Fact]
    public void AReplayIsRefusedByTheReceiversNumbers()
    {
        var e = SuperDropSamples.Section(File, "envelopes")[0];
        var numbers = new SuperDropPassOnNumbers(SuperDropPassOnLimits.ReplayCapacity, SuperDropPassOnLimits.ReplaySeconds);
        var now = At(e.GetProperty("sent").GetInt64() + 1);
        Assert.True(numbers.Insert(H(e, "number"), now));
        Assert.False(numbers.Insert(H(e, "number"), now));
        Assert.True(numbers.Contains(H(e, "number"), now));
    }

    [Fact]
    public void TicketsAreOneTimeAndBound()
    {
        var tickets = new SuperDropPassOnTickets();
        var a = SuperDropId.FromPublicKey(SuperDropEcKey.Generate().PublicKey)!;
        var b = SuperDropId.FromPublicKey(SuperDropEcKey.Generate().PublicKey)!;
        var digest = SuperDropPassOnTickets.Digest(3, 1000);
        var now = At(1_800_000_000);
        var t = tickets.Make(a, digest, now)!;
        Assert.False(tickets.Spend(t, b, digest, now));                                   // another computer
        Assert.False(tickets.Spend(t, a, SuperDropPassOnTickets.Digest(4, 1000), now));  // another question
        Assert.True(tickets.Spend(t, a, digest, now));
        Assert.False(tickets.Spend(t, a, digest, now));                                   // once
        var old = tickets.Make(a, digest, now)!;
        Assert.False(tickets.Spend(old, a, digest, now + TimeSpan.FromSeconds(121)));      // expired
        for (var i = 0; i < 20; i++) tickets.Make(a, digest, now);
        Assert.Equal(SuperDropPassOnLimits.TicketCapacity, tickets.Count);
    }

    private sealed class FakeAdmitter(SuperDropPassOnAdmission answer) : ISuperDropPassOnAdmitter
    {
        public int Asked;
        public SuperDropPassOnAdmission Admit(SuperDropId sender) { Asked++; return answer; }
    }

    [Fact]
    public void ReceivingAsksTheAdmitterBeforeAnythingIsShown()
    {
        var e = SuperDropSamples.Section(File, "envelopes")[0];
        var opened = SuperDropPassOnMessage.Open(Parse(H(e, "envelope")), Identity(e, "recipient"), At(e.GetProperty("sent").GetInt64() + 1)).Value!;
        var blocked = new FakeAdmitter(new SuperDropPassOnAdmission.Blocked());
        Assert.IsType<SuperDropPassOnReceiving.Verdict.RefusedBlocked>(SuperDropPassOnReceiving.Judge(opened, blocked));
        Assert.IsType<SuperDropPassOnReceiving.Verdict.RefusedLimited>(SuperDropPassOnReceiving.Judge(opened, new FakeAdmitter(new SuperDropPassOnAdmission.Limited(9))));
        Assert.IsType<SuperDropPassOnReceiving.Verdict.Show>(SuperDropPassOnReceiving.Judge(opened, new FakeAdmitter(new SuperDropPassOnAdmission.Show())));
        // an answer is no question
        var answer = SuperDropSamples.Section(File, "envelopes").First(x => x.GetProperty("type").GetInt32() == 2);
        var openedAnswer = SuperDropPassOnMessage.Open(Parse(H(answer, "envelope")), Identity(answer, "recipient"), At(answer.GetProperty("sent").GetInt64() + 1)).Value!;
        var admitter = new FakeAdmitter(new SuperDropPassOnAdmission.Show());
        Assert.IsType<SuperDropPassOnReceiving.Verdict.Malformed>(SuperDropPassOnReceiving.Judge(openedAnswer, admitter));
        Assert.Equal(0, admitter.Asked);
    }

    [Fact]
    public void RoutesPreferTheNetworkAndNeedAKeyAndTheSwitch()
    {
        var token = new byte[12];
        Assert.IsType<SuperDropPassOnRoute.Network>(SuperDropPassOnRoute.Choose(true, (token, 2), true, true));
        Assert.IsType<SuperDropPassOnRoute.PassOn>(SuperDropPassOnRoute.Choose(false, (token, 2), true, true));
        Assert.IsType<SuperDropPassOnRoute.Unreachable>(SuperDropPassOnRoute.Choose(false, (token, 2), false, true));
        Assert.IsType<SuperDropPassOnRoute.Unreachable>(SuperDropPassOnRoute.Choose(false, (token, 2), true, false));
        Assert.IsType<SuperDropPassOnRoute.Unreachable>(SuperDropPassOnRoute.Choose(false, null, true, true));
        Assert.True(SuperDropPassOnSwitch.HelperPasses(new(), true, true, false, false));
        Assert.False(SuperDropPassOnSwitch.HelperPasses(new(), false, true, false, false));
        Assert.False(SuperDropPassOnSwitch.HelperPasses(new(), true, false, false, false));
        Assert.False(SuperDropPassOnSwitch.HelperPasses(new(), true, true, true, false));
        Assert.False(SuperDropPassOnSwitch.HelperPasses(new(), true, true, false, true));
        Assert.False(SuperDropPassOnSwitch.HelperPasses(new(false), true, true, false, false));
    }

    // The link

    [Fact]
    public void TheFirstFrameDecidesWhoOwnsTheLink()
    {
        var e = SuperDropSamples.Section(File, "envelopes")[0];
        var frame = SuperDropPassOnLink.Encode(H(e, "envelope"));
        var d = new SuperDropPassOnLink.Dispatcher();
        Assert.IsType<SuperDropPassOnLink.Verdict.NeedMore>(d.Append(frame[..3]));
        Assert.IsType<SuperDropPassOnLink.Verdict.Reading>(d.Append(frame[3..100]));
        var done = Assert.IsType<SuperDropPassOnLink.Verdict.Envelope>(d.Append(frame[100..]));
        Assert.Equal(Hx(H(e, "envelope")), Hx(done.Bytes));
        Assert.IsType<SuperDropPassOnLink.Verdict.Close>(d.Append([0]));

        // the share's frames are not ours: every byte read so far goes on
        var share = SuperDropShareFrame.Encode(SuperDropShareFrame.TypeInit, new byte[200]);
        var s = new SuperDropPassOnLink.Dispatcher();
        var verdict = Assert.IsType<SuperDropPassOnLink.Verdict.ShareChannel>(s.Append(share[..7]));
        Assert.Equal(7, verdict.Replay.Length);

        // a near message
        var near = SuperDropWhoIsNear.Encode(new(new byte[12], []))!;
        Assert.Equal(Hx(near), Hx(Assert.IsType<SuperDropPassOnLink.Verdict.WhoIsNear>(new SuperDropPassOnLink.Dispatcher().Append(SuperDropPassOnLink.EncodeWhoIsNear(near))).Bytes));
    }

    [Fact]
    public void HostileFirstFramesCloseTheLink()
    {
        foreach (var bad in new[]
        {
            new byte[] { 0, 0, 0, 5, 0x99, 1, 2, 3, 4 },                       // unknown type
            new byte[] { 0xff, 0xff, 0xff, 0xff, 0x10 },                       // a length of four billion
            new byte[] { 0, 0, 0, 0, 0x10 },                                   // an empty frame
            new byte[] { 0, 0, 0, 10, 0x10, 1, 2, 3, 4, 5, 6, 7, 8, 9 },       // an envelope that is too small to hold a header
            new byte[] { 0, 0, 0x08, 0x20, 0x10 },                             // an envelope over 2048 bytes
        })
            Assert.IsType<SuperDropPassOnLink.Verdict.Close>(new SuperDropPassOnLink.Dispatcher().Append(bad));
        // bytes after the frame
        var frame = SuperDropPassOnLink.Encode(new byte[100]);
        Assert.IsType<SuperDropPassOnLink.Verdict.Close>(new SuperDropPassOnLink.Dispatcher().Append([.. frame, 1]));
    }

    [Fact]
    public void ASilentHolderIsEvictedAfterHalfTheCutOff()
    {
        Assert.Equal(SuperDropPassOnLink.AdmissionKind.Take, SuperDropPassOnLink.Admission.Decide(null));
        Assert.Equal(SuperDropPassOnLink.AdmissionKind.Refuse, SuperDropPassOnLink.Admission.Decide(0.5));
        Assert.Equal(SuperDropPassOnLink.AdmissionKind.Refuse, SuperDropPassOnLink.Admission.Decide(4.9));
        Assert.Equal(SuperDropPassOnLink.AdmissionKind.EvictSilentAndTake, SuperDropPassOnLink.Admission.Decide(5.0));
        Assert.Equal(SuperDropPassOnLink.AdmissionKind.EvictSilentAndTake, SuperDropPassOnLink.Admission.Decide(9.0));
    }

    // Who is near

    [Fact]
    public void FarComputersAndEdgesComeOnlyFromWhatWasSaid()
    {
        byte[] T(int n) => Enumerable.Repeat((byte)n, 12).ToArray();
        var book = new SuperDropFarBook();
        var now = At(1_800_000_000);
        // B (token 2) says: it measured C (3) at 4 m, and it heard from C that D (4) is 6 m from C
        var message = SuperDropWhoIsNear.Encode(new(T(2), [new(T(2), T(3), 40, 0), new(T(3), T(4), 60, 1)]))!;
        book.Add(message, now);
        book.Add([1, 2, 3], now);
        Assert.Equal(1, book.Refused);
        var heard = new HashSet<string> { SuperDropRadioBytes.Hex(T(2)) };
        var mine = new HashSet<string> { SuperDropRadioBytes.Hex(T(1)) };
        var far = book.FarComputers(now, heard, mine);
        Assert.Equal(["03030303", "04040404"], far.Select(f => f.Token[..8]).OrderBy(x => x));
        Assert.Equal(1, far.First(f => f.Token.StartsWith("0303")).Steps);
        Assert.Equal(2, far.First(f => f.Token.StartsWith("0404")).Steps);
        var edges = book.Edges(now, t => t);
        Assert.Equal(1.0, edges.First(e => e.A.StartsWith("0202") || e.B.StartsWith("0202")).Factor);
        Assert.Equal(0.5, edges.First(e => e.A.StartsWith("0404") || e.B.StartsWith("0404")).Factor);
        // entries live a minute
        Assert.Empty(book.FarComputers(now + TimeSpan.FromSeconds(61), heard, mine));
        book.Expire(now + TimeSpan.FromSeconds(61));
        Assert.Equal(0, book.SenderCount);
        // composing never repeats an entry about me and ages what it passes on
        var composed = SuperDropWhoIsNear.Compose(T(1), [(T(2), 3.0)], [new(T(3), T(4), 60, 1), new(T(1), T(9), 10, 0), new(T(5), T(6), 10, 2)]);
        Assert.Equal(2, composed.Entries.Count);
        Assert.Equal(2, composed.Entries[1].Age);
    }
}
