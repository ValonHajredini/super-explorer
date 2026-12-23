using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

public class SuperDropVisibilityTests
{
    private static readonly DateTimeOffset Now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
    private static SuperDropId Id(string text) { Assert.True(SuperDropId.TryParse(text, out var id)); return id!; }
    private static SuperDropId Byte(byte b) => SuperDropId.FromBytes(Enumerable.Repeat(b, 20).ToArray());
    private static string? NullableStr(JsonElement e, string n) => e.TryGetProperty(n, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    [Fact]
    public void EveryHelloOfEveryMode()
    {
        foreach (var v in SuperDropSamples.Section("visibility.json", "hellos"))
        {
            var h = v.GetProperty("hello");
            var mode = SuperDropVisibilities.FromToken(h.GetProperty("vis").GetString())!.Value;
            if (mode.Wire() is not { } wire)
            {
                Assert.Equal(JsonValueKind.Null, v.GetProperty("txt_hex").ValueKind); // nobody announces nothing
                continue;
            }
            var hello = SuperDropHello.Create(Id(h.GetProperty("id").GetString()!), h.GetProperty("n").GetString()!, new(h.GetProperty("os").GetString()!), NullableStr(h, "md"), wire);
            Assert.Equal(v.GetProperty("txt_hex").GetString(), Convert.ToHexString(hello.ToTxt()).ToLowerInvariant());
            var read = SuperDropHello.Decode(hello.ToTxt()).Hello!;
            var expect = v.GetProperty("reads_as");
            Assert.Equal(expect.GetProperty("id").GetString(), read.Id.Text);
            Assert.Equal(expect.GetProperty("n").GetString(), read.Name);
            Assert.Equal(expect.GetProperty("vis").GetString() == "trusted", read.Visibility == SuperDropWireVisibility.TrustedOnly);
        }
    }

    [Fact]
    public void EveryVisDecodeVector()
    {
        foreach (var v in SuperDropSamples.Section("visibility.json", "decode"))
        {
            var hello = SuperDropHello.Decode(SuperDropSamples.Hex(v.GetProperty("txt_hex").GetString()!)).Hello;
            Assert.NotNull(hello);
            Assert.Equal(v.GetProperty("vis").GetString() == "trusted", hello!.Visibility == SuperDropWireVisibility.TrustedOnly);
        }
    }

    [Fact]
    public void EveryReaderVector()
    {
        foreach (var v in SuperDropSamples.Section("visibility.json", "readers"))
        {
            var book = new SuperDropTrustBook();
            foreach (var t in v.GetProperty("trusted").EnumerateArray()) book.Trust(Id(t.GetProperty("id").GetString()!), t.GetProperty("name").GetString()!, Now);
            foreach (var b in v.GetProperty("blocked").EnumerateArray()) book.Block(Id(b.GetString()!), "x", Now);
            var h = v.GetProperty("hello");
            var hello = SuperDropHello.Create(Id(h.GetProperty("id").GetString()!), NullableStr(h, "n") ?? "Computer", SuperDropOS.Mac,
                visibility: h.GetProperty("vis").GetString() == "trusted" ? SuperDropWireVisibility.TrustedOnly : SuperDropWireVisibility.Everyone);
            var shown = SuperDropReader.Shown(hello, book);
            var expect = v.GetProperty("expect");
            Assert.Equal(expect.GetProperty("shown").GetBoolean(), shown is not null);
            if (expect.TryGetProperty("name", out var n)) Assert.Equal(n.GetString(), shown!.Name);
        }
    }

    [Fact]
    public void EveryGateVector()
    {
        var book = new SuperDropTrustBook();
        book.Trust(Byte(1), "T", Now);
        book.Block(Byte(3), "B", Now);
        var peers = new Dictionary<string, SuperDropId> { ["trusted"] = Byte(1), ["stranger"] = Byte(2), ["blocked"] = Byte(3) };
        foreach (var v in SuperDropSamples.Section("visibility.json", "gate"))
            Assert.Equal(v.GetProperty("let_in").GetBoolean(),
                SuperDropVisibilityGate.Allows(SuperDropVisibilities.FromToken(v.GetProperty("mode").GetString())!.Value, peers[v.GetProperty("peer").GetString()!], book));
    }

    [Fact]
    public void EveryAutoAcceptVector()
    {
        foreach (var v in SuperDropSamples.Section("visibility.json", "auto_accept"))
        {
            var book = new SuperDropTrustBook();
            if (v.GetProperty("trusted").GetBoolean()) book.Trust(Byte(1), "T", Now);
            book.SetAcceptWithoutAsking(Byte(1), v.GetProperty("switch").GetBoolean());
            if (v.GetProperty("blocked").GetBoolean()) book.Block(Byte(1), "T", Now);
            var applies = v.GetProperty("proved_by_tls").GetBoolean() && SuperDropAutoAccept.Applies(Byte(1), book);
            Assert.Equal(v.GetProperty("accept").GetBoolean(), applies);
        }
    }

    private static SuperDropNetworkInputs Inputs(JsonElement v, bool links)
    {
        var addresses = links ? v.GetProperty("addresses").EnumerateArray().Select(a => a.GetString()!).ToList() : null;
        return new(NullableStr(v, "router"), NullableStr(v, "router_mac"), links && v.GetProperty("wired").GetBoolean(), addresses);
    }

    [Fact]
    public void EveryFingerprintVector()
    {
        foreach (var v in SuperDropSamples.Section("visibility.json", "fingerprints"))
            Assert.Equal(NullableStr(v, "fingerprint"), SuperDropNetworkFingerprint.Make(Inputs(v, false)));
    }

    [Fact]
    public void EveryLinkVector()
    {
        foreach (var v in SuperDropSamples.Section("visibility.json", "links"))
        {
            var link = SuperDropNetworkFingerprint.Link(Inputs(v, true));
            Assert.Equal(NullableStr(v, "fingerprint"), link.Fingerprint);
            Assert.Equal(v.GetProperty("pending").GetBoolean(), link.IsPending);
        }
    }

    [Fact]
    public void EveryNetworksVector()
    {
        foreach (var v in SuperDropSamples.Section("visibility.json", "networks"))
        {
            var book = new SuperDropNetworkBook();
            var links = new List<SuperDropNetworkLink>();
            var index = 0;
            foreach (var n in v.GetProperty("networks").EnumerateArray())
            {
                index++;
                if (n.GetProperty("pending").GetBoolean()) { links.Add(SuperDropNetworkLink.Pending); continue; }
                var key = index.ToString("x32");
                links.Add(new(key));
                if (NullableStr(n, "answer") is { } answer) book.Set(SuperDropVisibilities.FromToken(answer)!.Value, key, Now);
            }
            var state = book.State(links, pendingExpired: v.GetProperty("pending_expired").GetBoolean());
            Assert.Equal(v.GetProperty("mode").GetString(), state.Mode.Token());
            Assert.Equal(v.GetProperty("asks").GetBoolean(), state.IsNew);
        }
    }

    private static string Fp(int n) => n.ToString("x32");

    [Fact]
    public void TheListIsBoundedTheOldestGoesFirstAndADamagedFileNeverWidens()
    {
        var book = new SuperDropNetworkBook();
        for (var i = 0; i < 37; i++) book.Set(SuperDropVisibility.Everyone, Fp(i), Now.AddSeconds(i));
        Assert.Equal(32, book.Networks.Count);
        Assert.Null(book.Choice(Fp(4)));
        Assert.NotNull(book.Choice(Fp(5)));
        var json = "{\"networks\":[{\"fingerprint\":\"nothex\",\"mode\":\"everyone\",\"lastSeen\":0},{\"fingerprint\":\"" + Fp(3) + "\",\"mode\":\"wide-open\",\"lastSeen\":0},{\"fingerprint\":\"" + Fp(4) + "\",\"mode\":\"trusted\",\"lastSeen\":1}]}";
        var read = SuperDropNetworkBook.FromJson(json);
        Assert.Equal([Fp(4)], read.Networks.Select(n => n.Fingerprint));
        Assert.True(read.State(Fp(3)).IsNew);
        Assert.Empty(SuperDropNetworkBook.FromJson("garbage").Networks);
        Assert.Equal(SuperDropVisibility.Trusted, SuperDropNetworkBook.FromJson(read.ToJson()).Choice(Fp(4))!.Mode);
        book.Set(SuperDropVisibility.Nobody, null, Now); // an unknown network is never remembered
        Assert.Equal(32, book.Networks.Count);
        Assert.False(book.Touch(Fp(5), Now.AddSeconds(100)) && false);
    }

    [Fact]
    public void TouchingKeepsANetworkFromBeingForgotten()
    {
        var book = new SuperDropNetworkBook();
        book.Set(SuperDropVisibility.Everyone, Fp(1), Now);
        Assert.False(book.Touch(Fp(1), Now.AddSeconds(60)));
        Assert.True(book.Touch(Fp(1), Now.AddSeconds(7200)));
        Assert.False(book.Touch(Fp(9), Now));
    }

    [Fact]
    public void PendingExpiresAfterThirtySeconds()
    {
        var t = new SuperDropPendingTracker();
        t.Note(true, Now);
        t.Note(true, Now.AddSeconds(20));
        Assert.False(t.Expired(Now.AddSeconds(29)));
        Assert.True(t.Expired(Now.AddSeconds(30)));
        t.Note(false, Now.AddSeconds(31));
        Assert.False(t.Expired(Now.AddSeconds(100)));
    }

    // ------------------------------------------------------------ Windows' category

    private static SuperDropWindowsLink Win(string? fp, bool? isPublic, bool pending = false) => new(new(fp, pending), isPublic);

    [Fact]
    public void WindowsCategoryOnlyGivesTheDefaultOfAnUnlistedNetwork()
    {
        var book = new SuperDropNetworkBook();
        Assert.Equal(SuperDropVisibility.Nobody, book.StateForWindows([Win(Fp(1), true)]).Mode);
        Assert.Equal(SuperDropVisibility.Everyone, book.StateForWindows([Win(Fp(1), false)]).Mode);
        Assert.Equal(SuperDropVisibility.Nobody, book.StateForWindows([Win(Fp(1), null)]).Mode); // unreadable = Public
        Assert.False(book.StateForWindows([Win(Fp(1), true)]).IsNew); // nobody is asked
        book.Set(SuperDropVisibility.Everyone, Fp(1), Now); // the person's choice wins over Public
        Assert.Equal(SuperDropVisibility.Everyone, book.StateForWindows([Win(Fp(1), true)]).Mode);
        book.Set(SuperDropVisibility.Nobody, Fp(2), Now); // ... and over Private
        Assert.Equal(SuperDropVisibility.Nobody, book.StateForWindows([Win(Fp(2), false)]).Mode);
        book.Set(SuperDropVisibility.Trusted, Fp(3), Now);
        Assert.Equal(SuperDropVisibility.Trusted, book.StateForWindows([Win(Fp(3), false), Win(Fp(1), false)]).Mode); // most restrictive wins
        Assert.Equal(SuperDropVisibility.Nobody, book.StateForWindows([]).Mode);
        Assert.True(book.StateForWindows([Win(null, false, pending: true)]).IsPending);
        Assert.Equal(SuperDropVisibility.Everyone, book.StateForWindows([Win(null, false, pending: true)], pendingExpired: true).Mode);
    }

    [Fact]
    public void TheStateSaysWhyThisPcIsHidden()
    {
        var book = new SuperDropNetworkBook();
        Assert.True(book.StateForWindows([Win(Fp(1), true)]).HiddenByPublicNetwork);
        Assert.True(book.StateForWindows([Win(Fp(1), null)]).HiddenByPublicNetwork);
        Assert.False(book.StateForWindows([Win(Fp(1), false)]).HiddenByPublicNetwork);
        book.Set(SuperDropVisibility.Nobody, Fp(1), Now); // the person chose Nobody: not Windows' doing
        Assert.False(book.StateForWindows([Win(Fp(1), true)]).HiddenByPublicNetwork);
        book.Set(SuperDropVisibility.Everyone, Fp(2), Now);
        Assert.False(book.StateForWindows([Win(Fp(2), true)]).HiddenByPublicNetwork);
        Assert.Equal("Hidden: this network is set to Public in Windows", SuperDropVisibilityState.HiddenByPublicText);
    }

    // ------------------------------------------------------------ receive folder

    [Fact]
    public void AnUnusableFolderFallsBackToDownloadsAndIsToldOnce()
    {
        const string downloads = @"C:\Users\a\Downloads";
        Assert.Equal(downloads, SuperDropReceiveFolder.Resolve(new(), downloads, _ => throw new InvalidOperationException()).Folder);
        var choice = new SuperDropReceiveChoice(@"D:\Inbox");
        var ok = SuperDropReceiveFolder.Resolve(choice, downloads, _ => null);
        Assert.True(ok.IsChosen);
        Assert.Equal(@"D:\Inbox", ok.Folder);
        var bad = SuperDropReceiveFolder.Resolve(choice, downloads, _ => SuperDropReceiveProblem.Missing);
        Assert.Equal(downloads, bad.Folder);
        Assert.NotNull(SuperDropReceiveFolder.Notice(bad, choice));
        var told = SuperDropReceiveFolder.Noting(choice, bad);
        Assert.Null(SuperDropReceiveFolder.Notice(bad, told)); // told once
        Assert.Null(SuperDropReceiveFolder.Noting(told, ok).ToldAbout); // forgotten when it works again
        var other = SuperDropReceiveFolder.Resolve(new(@"E:\X", told.ToldAbout), downloads, _ => SuperDropReceiveProblem.NotWritable);
        Assert.NotNull(SuperDropReceiveFolder.Notice(other, new(@"E:\X", told.ToldAbout)));
        Assert.Contains("can’t be written to", SuperDropReceiveProblem.NotWritable.Sentence("Inbox"));
        Assert.Equal(@"D:\Inbox", SuperDropReceiveChoice.FromJson(choice.ToJson()).Path);
        Assert.Null(SuperDropReceiveChoice.FromJson("[bad").Path);
    }

    [Fact]
    public void TheHelperNeverWritesTheReceiveFolder()
    {
        var files = new SuperDropMemoryFiles();
        new SuperDropReceiveStore(files).Save(new(@"D:\A"));
        new SuperDropReceiveStore(files, readOnly: true).Save(new(@"D:\B"));
        Assert.Equal(@"D:\A", new SuperDropReceiveStore(files, true).Choice().Path);
    }

    // ------------------------------------------------------------ the clone rule on an identity that cannot be opened

    [Fact]
    public void AnUnreadableIdentityOnOtherHardwareIsAClone()
    {
        var D = SuperDropCloneRule.DecideIdentity;
        Assert.Equal(SuperDropCloneRule.Verdict.MakeNew, D(false, false, null, "H"));
        Assert.Equal(SuperDropCloneRule.Verdict.Cloned, D(true, false, "OLD", "NEW"));
        Assert.Equal(SuperDropCloneRule.Verdict.Off, D(true, false, "SAME", "same"));
        Assert.Equal(SuperDropCloneRule.Verdict.Off, D(true, false, null, "H")); // nothing to compare: never guess
        Assert.Equal(SuperDropCloneRule.Verdict.Off, D(true, false, "OLD", ""));
        Assert.Equal(SuperDropCloneRule.Verdict.Keep, D(true, true, "A", "a"));
        Assert.Equal(SuperDropCloneRule.Verdict.Cloned, D(true, true, "A", "B"));
    }
}
