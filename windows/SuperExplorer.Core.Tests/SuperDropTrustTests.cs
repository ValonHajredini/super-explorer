using System.Security.Cryptography;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

public class SuperDropTrustTests
{
    private static readonly DateTimeOffset Now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);

    private static SuperDropId Id(byte b) => SuperDropId.FromBytes(Enumerable.Repeat(b, 20).ToArray());

    private static (SuperDropId Id, byte[] Key) RealKey()
    {
        using var ec = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var p = ec.ExportParameters(false);
        var key = new byte[] { 4 }.Concat(p.Q.X!).Concat(p.Q.Y!).ToArray();
        return (SuperDropId.FromPublicKey(key)!, key);
    }

    [Fact]
    public void TrustingAndBlockingAreExclusive()
    {
        var book = new SuperDropTrustBook();
        book.Trust(Id(1), "Office", Now);
        Assert.True(book.IsTrusted(Id(1)));
        book.Block(Id(1), "Office", Now);
        Assert.False(book.IsTrusted(Id(1)));
        Assert.True(book.IsBlocked(Id(1)));
        book.Trust(Id(1), "Office", Now); // trusting a blocked computer unblocks it (the person pressed "They match")
        Assert.False(book.IsBlocked(Id(1)));
        book.Trust(Id(1), "Renamed", Now.AddDays(1));
        Assert.Equal(Now, book.TrustedEntry(Id(1))!.Since);
        Assert.Equal("Renamed", book.TrustedEntry(Id(1))!.Name);
        book.Unblock(Id(1));
        book.StopTrusting(Id(1));
        Assert.False(book.IsTrusted(Id(1)));
    }

    [Fact]
    public void AKeyIsKeptOnlyWhenItHashesToTheId()
    {
        var (id, key) = RealKey();
        var book = new SuperDropTrustBook();
        book.Trust(id, "A", Now, key);
        Assert.NotNull(book.TrustedEntry(id)!.Key);
        book.Trust(Id(9), "B", Now, key); // another ID: the key is dropped
        Assert.Null(book.TrustedEntry(Id(9))!.Key);
        Assert.False(book.NoteKey(Id(9), key));
        Assert.True(book.NoteKey(Id(9), key) == false);
        var again = SuperDropTrustBook.Read(book.ToJson()).Book;
        Assert.NotNull(again.TrustedEntry(id)!.Key);
        Assert.Null(again.TrustedEntry(Id(9))!.Key);
        book.Block(id, "A", Now);
        Assert.Null(book.Blocked[0].Key); // a block removes the key with the entry
        Assert.False(book.NoteKey(id, key)); // nothing is sealed to a blocked computer
    }

    [Fact]
    public void AcceptWithoutAskingLivesAndDiesWithTheTrust()
    {
        var book = new SuperDropTrustBook();
        book.SetAcceptWithoutAsking(Id(1), true); // not trusted: nothing happens
        Assert.False(SuperDropAutoAccept.Applies(Id(1), book));
        book.Trust(Id(1), "A", Now);
        book.SetAcceptWithoutAsking(Id(1), true);
        Assert.True(SuperDropAutoAccept.Applies(Id(1), SuperDropTrustBook.Read(book.ToJson()).Book));
        book.StopTrusting(Id(1));
        book.Trust(Id(1), "A", Now);
        Assert.False(SuperDropAutoAccept.Applies(Id(1), book));
    }

    [Fact]
    public void ALookalikeIsAnotherComputerWithATrustedName()
    {
        var book = new SuperDropTrustBook();
        book.Trust(Id(1), "Straße", Now);
        Assert.Equal("Straße", book.Lookalike(Id(2), " STRASSE\u202e ")!.Name);
        Assert.Null(book.Lookalike(Id(1), "STRASSE")); // the trusted computer itself is no lookalike
        Assert.Null(book.Lookalike(Id(2), "Other"));
        Assert.Null(book.Lookalike(Id(2), "\u202e "));
        book.Trust(Id(2), "STRASSE", Now);
        Assert.Null(book.Lookalike(Id(2), "STRASSE"));
    }

    [Fact]
    public void ARenameKeepsTheCheck()
    {
        var book = new SuperDropTrustBook();
        book.Trust(Id(1), "Old", Now);
        Assert.True(book.NoteName(Id(1), "New"));
        Assert.False(book.NoteName(Id(1), "New"));
        Assert.False(book.NoteName(Id(1), "\u202e"));
        Assert.False(book.NoteName(Id(2), "x"));
        Assert.True(book.IsTrusted(Id(1)));
    }

    [Fact]
    public void ANameIsStoredCleanAndShort()
    {
        var e = new SuperDropTrustEntry(Id(1), "\u202e" + new string('x', 200), Now);
        Assert.Equal(80, e.Name.Length);
    }

    [Fact]
    public void ADamagedFileFailsSafeAndIsReported()
    {
        Assert.False(SuperDropTrustBook.Read(null).IsDamaged);
        Assert.True(SuperDropTrustBook.Read("").IsUnreadable == true || SuperDropTrustBook.Read("").Book.Trusted.Count == 0);
        foreach (var junk in new[] { "not json", "[]", "5", "{\"trusted\":5}", "{\"blocked\":{}}", "{\"trusted\":\"x\"}" })
        {
            var r = SuperDropTrustBook.Read(junk);
            Assert.True(r.IsUnreadable, junk);
            Assert.Empty(r.Book.Trusted);
        }
        var good = Id(7);
        var json = "{\"trusted\":[{\"id\":\"" + good.Text + "\",\"name\":\"Ok\",\"since\":5},{\"id\":\"bad\"},3,null],\"blocked\":[{\"name\":\"no id\"}]}";
        var reading = SuperDropTrustBook.Read(json);
        Assert.False(reading.IsUnreadable);
        Assert.Equal(4, reading.LostEntries);
        Assert.True(reading.IsDamaged);
        Assert.True(reading.Book.IsTrusted(good));
        Assert.Empty(SuperDropTrustBook.Read("{}").Book.Trusted);
        Assert.False(SuperDropTrustBook.Read("{}").IsDamaged);
    }

    [Fact]
    public void AComputerOnBothListsIsBlocked()
    {
        var e = "{\"id\":\"" + Id(3).Text + "\",\"name\":\"X\",\"since\":1}";
        var book = SuperDropTrustBook.Read("{\"trusted\":[" + e + "],\"blocked\":[" + e + "]}").Book;
        Assert.True(book.IsBlocked(Id(3)));
        Assert.False(book.IsTrusted(Id(3)));
    }

    [Fact]
    public void ABlockedEntryOfAFileCarriesNeitherKeyNorSwitch()
    {
        var (id, key) = RealKey();
        var e = "{\"id\":\"" + id.Text + "\",\"name\":\"X\",\"since\":1,\"acceptWithoutAsking\":true,\"key\":\"" + Convert.ToHexString(key) + "\"}";
        var book = SuperDropTrustBook.Read("{\"blocked\":[" + e + "]}").Book;
        Assert.Null(book.Blocked[0].Key);
        Assert.False(book.Blocked[0].AcceptWithoutAsking);
    }

    [Fact]
    public void TheListsAreBounded()
    {
        var entries = Enumerable.Range(0, 2100).Select(i => new SuperDropTrustEntry(
            SuperDropId.FromBytes(Enumerable.Range(0, 20).Select(b => (byte)(b == 0 ? i & 255 : b == 1 ? i >> 8 : 0)).ToArray()), "n" + i, Now));
        Assert.Equal(2000, new SuperDropTrustBook(entries, []).Trusted.Count);
    }

    [Fact]
    public void TheFirstWriteOverADamagedFileKeepsACopyOnce()
    {
        var files = new SuperDropMemoryFiles();
        files.Write(SuperDropTrustStore.Name, "{\"trusted\":[5]}");
        var store = new SuperDropTrustStore(files);
        Assert.True(store.Read().IsDamaged);
        store.Update(b => b.Block(Id(1), "B", Now));
        Assert.Equal("{\"trusted\":[5]}", files.Read(SuperDropTrustStore.DamagedCopyName));
        Assert.False(store.Read().IsDamaged);
        files.Write(SuperDropTrustStore.Name, "garbage");
        store.Update(b => b.Block(Id(2), "B", Now));
        Assert.Equal("{\"trusted\":[5]}", files.Read(SuperDropTrustStore.DamagedCopyName)); // the first evidence stays
    }

    [Fact]
    public void TheHelperNeverWrites()
    {
        var files = new SuperDropMemoryFiles();
        new SuperDropTrustStore(files).Update(b => b.Trust(Id(1), "A", Now));
        var writes = files.Writes;
        var helper = new SuperDropTrustStore(files, readOnly: true);
        helper.Update(b => b.Block(Id(1), "A", Now));
        Assert.Equal(writes, files.Writes);
        Assert.True(helper.Book().IsTrusted(Id(1)));
    }

    // ------------------------------------------------------------ limits and admission

    [Fact]
    public void StrangersAreLimitedPerComputerAndInAll()
    {
        var limits = new SuperDropStrangerLimits();
        for (var i = 0; i < 3; i++) Assert.Null(limits.Admit(Id(1), Now.AddSeconds(i)));
        Assert.Equal(598, limits.Admit(Id(1), Now.AddSeconds(2))); // the oldest (at 0) leaves at 600; 600 - 2 = 598
        Assert.Equal(598, limits.Admit(Id(1), Now.AddSeconds(2))); // a refused one is not counted: same answer
        Assert.Null(limits.Admit(Id(1), Now.AddSeconds(601))); // the oldest left
        var all = new SuperDropStrangerLimits();
        for (byte i = 10; i < 22; i++) Assert.Null(all.Admit(Id(i), Now));
        Assert.Equal(600, all.Admit(Id(99), Now)); // the 13th stranger-question
        Assert.Equal(1, all.Admit(Id(99), Now.AddSeconds(599)));
        Assert.Null(all.Admit(Id(99), Now.AddSeconds(601)));
    }

    [Fact]
    public void TheWaitIsAtLeastOneAndTheMostOfBothLimits()
    {
        var limits = new SuperDropStrangerLimits(perComputer: 1, allStrangers: 12);
        Assert.Null(limits.Admit(Id(1), Now));
        Assert.Equal(1, limits.Admit(Id(1), Now.AddSeconds(599.5)));
    }

    private static SuperDropAdmitter Admitter(SuperDropMemoryFiles files, Func<SuperDropVisibility>? mode = null, Func<DateTimeOffset>? clock = null) =>
        new(new SuperDropTrustStore(files), clock ?? (() => Now), mode);

    [Fact]
    public void BlockedFirstTrustedThroughStrangersCounted()
    {
        var files = new SuperDropMemoryFiles();
        var store = new SuperDropTrustStore(files);
        store.Update(b => { b.Trust(Id(1), "T", Now); b.Block(Id(2), "B", Now); });
        var admitter = Admitter(files);
        Assert.Equal(SuperDropAdmission.Blocked, admitter.Admit(Id(2)));
        for (var i = 0; i < 20; i++) Assert.Equal(SuperDropAdmission.Show, admitter.Admit(Id(1)));
        for (var i = 0; i < 3; i++) Assert.Equal(SuperDropAdmission.Show, admitter.Admit(Id(3)));
        var limited = admitter.Admit(Id(3));
        Assert.Equal(SuperDropAdmissionKind.Limited, limited.Kind);
        Assert.Equal(600, limited.WaitSeconds);
    }

    [Fact]
    public void TheModeRefusesWithTheLimitsAnswerAndCountsNothing()
    {
        var files = new SuperDropMemoryFiles();
        new SuperDropTrustStore(files).Update(b => { b.Trust(Id(1), "T", Now); b.Block(Id(2), "B", Now); });
        var mode = SuperDropVisibility.Trusted;
        var admitter = Admitter(files, () => mode);
        Assert.Equal(SuperDropAdmission.Show, admitter.Admit(Id(1)));
        Assert.Equal(SuperDropAdmission.Limited(600), admitter.Admit(Id(3)));
        Assert.Equal(SuperDropAdmission.Limited(600), admitter.Admit(Id(2))); // a blocked computer looks the same: nothing is told
        mode = SuperDropVisibility.Nobody;
        Assert.Equal(SuperDropAdmission.Limited(600), admitter.Admit(Id(1)));
        mode = SuperDropVisibility.Everyone;
        for (var i = 0; i < 3; i++) Assert.Equal(SuperDropAdmission.Show, admitter.Admit(Id(3))); // the refusals above counted for nothing
    }

    [Fact]
    public void PeekCountsNothingAndAnswersBlockAndMode()
    {
        var files = new SuperDropMemoryFiles();
        new SuperDropTrustStore(files).Update(b => b.Block(Id(2), "B", Now));
        var admitter = Admitter(files);
        for (var i = 0; i < 10; i++) Assert.Equal(SuperDropAdmission.Show, admitter.Peek(Id(3)));
        Assert.Equal(SuperDropAdmission.Blocked, admitter.Peek(Id(2)));
        Assert.Equal(SuperDropAdmission.Show, admitter.Admit(Id(3))); // still three questions to go
        Assert.Equal(SuperDropAdmission.Limited(600), Admitter(files, () => SuperDropVisibility.Nobody).Peek(Id(3)));
    }

    [Fact]
    public void TheWordsOfTrust()
    {
        Assert.Equal("OFFICE-PC isn’t taking more questions from you right now. Try again in 9 minutes.", SuperDropTrustText.Limited("OFFICE-PC", 521));
        Assert.Equal("X isn’t taking more questions from you right now. Try again in 1 minute.", SuperDropTrustText.Limited("X", 1));
        Assert.Equal("Not the Office you trust", SuperDropTrustText.LookalikeWarning("Office"));
        Assert.Equal("Code 482 913 — check that Office shows the same", SuperDropTrustText.CodeLine("482 913", "Office"));
    }
}
