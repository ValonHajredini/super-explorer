using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

/// <summary>Resume (§13), roads (§15.1), the line governor, the work list and the lane registry (§15.3-§15.5).</summary>
public class SuperDropWireResumeTests
{
    private static readonly SuperDropId A = SuperDropId.FromBytes(Enumerable.Repeat((byte)0xA1, 20).ToArray());
    private static readonly SuperDropId B = SuperDropId.FromBytes(Enumerable.Repeat((byte)0xB2, 20).ToArray());
    private const string Transfer = "0123456789abcdef0123456789abcdef";
    private static SuperDropId Peer(string name) => name == "A" ? A : B;

    private sealed class Held;

    private static (SuperDropResumeAnswerKind Kind, object? Held) Ask(JsonElement v, string heldFor, string askedBy, string? finishedFor, bool elsewhere, bool unknownIsLater)
    {
        var book = new SuperDropReceiveBook<Held>();
        if (heldFor.Length > 0) book.Add(Transfer, Peer(heldFor), new Held());
        if (finishedFor is { Length: > 0 }) book.MarkFinished(Transfer, Peer(finishedFor));
        if (elsewhere) book.NoteElsewhere([Transfer]);
        book.AnswerUnknownAsLater(unknownIsLater);
        var (kind, held) = book.Answer(Transfer, Peer(askedBy));
        return (kind, held);
    }

    private static string Word(SuperDropResumeAnswerKind kind) => kind switch
    {
        SuperDropResumeAnswerKind.Proceed => "have", SuperDropResumeAnswerKind.Unknown => "error unknown",
        SuperDropResumeAnswerKind.Later => "error later", _ => "saved",
    };

    private static string Str(JsonElement v, string name) => v.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString()! : "";

    [Fact]
    public void EveryWhoMayResumeAnswerIsTheSamples()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("resume.json", "who_may_resume"))
        {
            var (kind, _) = Ask(v, Str(v, "held_for"), Str(v, "asked_by"), Str(v, "finished_for"),
                v.TryGetProperty("elsewhere", out var e) && e.GetBoolean(), v.TryGetProperty("unknown_is_later", out var u) && u.GetBoolean());
            Assert.True(v.GetProperty("answer").GetString() == Word(kind), v.GetProperty("name").GetString());
            count++;
        }
        Assert.Equal(8, count);
    }

    [Fact]
    public void EveryBreakBeforeTheAnswerIsSeenResumesAsTheSampleSays()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("resume.json", "break_before_the_answer_is_seen"))
        {
            var (kind, _) = Ask(v, Str(v, "held_for"), Str(v, "asked_by"), Str(v, "finished_for"), v.TryGetProperty("elsewhere", out var e) && e.GetBoolean(), false);
            Assert.True(v.GetProperty("answer").GetString() == Word(kind), v.GetProperty("name").GetString());
            count++;
        }
        Assert.Equal(6, count);
    }

    [Fact]
    public void EveryChangedFileVerdictIsTheSamples()
    {
        static SuperDropStamp Stamp(JsonElement e) =>
            new(e.GetProperty("size").GetInt64(), e.GetProperty("mtime_ns").GetInt64(), e.GetProperty("device").GetInt64(), e.GetProperty("inode").GetUInt64());
        var count = 0;
        foreach (var v in SuperDropSamples.Section("resume.json", "changed_file"))
        {
            Assert.True(v.GetProperty("changed").GetBoolean() == SuperDropChangeRule.Changed(Stamp(v.GetProperty("listed")), Stamp(v.GetProperty("now"))), v.GetProperty("name").GetString());
            count++;
        }
        Assert.Equal(7, count);
    }

    [Fact]
    public void EveryProgressAfterHaveIsTheSamples()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("resume.json", "progress_after_have"))
        {
            var sizes = v.GetProperty("sizes").EnumerateArray().Select(e => e.GetInt64()).ToList();
            Assert.Equal(v.GetProperty("bytes").GetInt64(), SuperDropResume.BytesAfterHave(sizes, v.GetProperty("next").GetInt32(), v.GetProperty("at").GetInt64()));
            count++;
        }
        Assert.Equal(4, count);
    }

    [Fact]
    public void EveryContactLimitIsTheSamples()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("resume.json", "contact_limit"))
        {
            var contact = DateTimeOffset.FromUnixTimeSeconds(v.GetProperty("contact").GetInt64());
            var now = DateTimeOffset.FromUnixTimeSeconds(v.GetProperty("now").GetInt64());
            Assert.True(v.GetProperty("expired").GetBoolean() == SuperDropResume.IsExpired(contact, now, TimeSpan.FromSeconds(v.GetProperty("limit").GetInt64())), v.GetProperty("name").GetString());
            count++;
        }
        Assert.Equal(4, count);
        Assert.Equal(TimeSpan.FromHours(24), SuperDropResume.ContactLimit);
    }

    [Fact]
    public void TheRetrySchedule()
    {
        Assert.Equal(new double[] { 5, 10, 20, 40, 60, 60, 60 }, Enumerable.Range(0, 7).Select(SuperDropResume.RetryDelay));
        Assert.Equal(5, SuperDropResume.MinimumRetrySeconds);
        Assert.Equal(5, SuperDropResume.PingSeconds);
        Assert.Equal(15, SuperDropResume.DeadSeconds);
    }

    [Fact]
    public void TheNewestResumeTakesTheTransferOverAndTheOldLineIsLetGo()
    {
        var book = new SuperDropReceiveBook<Held>();
        var closed = 0;
        Assert.Null(book.TakeOver(Transfer, () => closed++));
        var old = book.TakeOver(Transfer, () => closed += 10);
        old!();
        Assert.Equal(1, closed);
    }

    [Fact]
    public void AFinishedTransferIsRememberedAndTheListIsBounded()
    {
        var book = new SuperDropReceiveBook<Held>();
        for (var i = 0; i < 250; i++) book.MarkFinished(i.ToString("x32"), A);
        Assert.Equal(SuperDropReceiveBook<Held>.FinishedLimit, book.MarkFinished(Transfer, A).Count);
        Assert.Equal(SuperDropResumeAnswerKind.Saved, book.Answer(Transfer, A).Kind);
        Assert.Equal(SuperDropResumeAnswerKind.Unknown, book.Answer(0.ToString("x32"), A).Kind);
    }

    [Fact]
    public void ARecordIsKeptOnlyWhileItIsValidAndRecent()
    {
        var saved = new SuperDropSavedList { Id = Transfer, Peer = A.Text };
        var now = DateTimeOffset.FromUnixTimeSeconds(2_000_000_000);
        var progress = new SuperDropProgress { Id = Transfer, Contact = now.ToUnixTimeSeconds() - 3600 };
        Assert.True(SuperDropResumeRules.Keeps(saved, progress, now));
        progress.Contact = now.ToUnixTimeSeconds() - 31 * 86400;
        Assert.False(SuperDropResumeRules.Keeps(saved, progress, now));
        progress.Contact = now.ToUnixTimeSeconds();
        progress.Id = "other";
        Assert.False(SuperDropResumeRules.Keeps(saved, progress, now));
        Assert.False(SuperDropResumeRules.Keeps(null, progress, now));
        saved.Peer = "not an id";
        progress.Id = Transfer;
        Assert.False(SuperDropResumeRules.Keeps(saved, progress, now));
    }

    [Fact]
    public void ReconcileTrustsTheDiskOverTheRecord()
    {
        var entries = new List<SuperDropEntry> { new("d", SuperDropEntryKind.Folder), new("d/a", SuperDropEntryKind.File, 100), new("d/b", SuperDropEntryKind.File, 200), new("d/c", SuperDropEntryKind.File, 300) };
        var offer = SuperDropWireListTests.OfferFor(entries);
        var list = new SuperDropList(offer, SuperDropNameRules.Windows);
        Assert.Null(list.Add(0, entries, true));
        var disk = new Dictionary<string, long> { ["d/a"] = 100, ["d/b"] = 200, ["d/c"] = 50 };
        long? Size(SuperDropPlannedEntry e) => disk.TryGetValue(e.WrittenPath, out var s) ? s : null;
        var r = SuperDropResumeRules.Reconcile(list, new SuperDropProgress { Id = Transfer, Next = 3, At = 80 }, Size);
        Assert.Equal((3, 50L, 2, 350L, 600L), (r.Next, r.At, r.FilesDone, r.Bytes, r.Expected));
        disk["d/a"] = 99;   // the first file is not whole: go on from there
        var r2 = SuperDropResumeRules.Reconcile(list, new SuperDropProgress { Id = Transfer, Next = 3, At = 80 }, Size);
        Assert.Equal((1, 0L, 0, 0L), (r2.Next, r2.At, r2.FilesDone, r2.Bytes));
        var skipped = SuperDropResumeRules.Reconcile(list, new SuperDropProgress { Id = Transfer, Next = 0, Skipped = [1] }, Size);
        Assert.Equal(2, skipped.Next);
        Assert.Equal(500L, skipped.Expected);
    }

    [Fact]
    public void ARecordTheListDoesNotAddUpToIsNotRebuilt()
    {
        var entries = new List<SuperDropEntry> { new("a.txt", SuperDropEntryKind.File, 5) };
        var offer = SuperDropWireListTests.OfferFor(entries) with { Id = Transfer };
        var parts = SuperDropMessages.SplitList(Transfer, entries);
        var saved = new SuperDropSavedList { Id = Transfer, Offer = SuperDropMessages.EncodeText(offer), Parts = parts.Select(SuperDropMessages.EncodeText).ToList() };
        Assert.NotNull(SuperDropResumeRules.Rebuild(saved, [[0L, 9L]], SuperDropNameRules.Windows, 0));
        var rebuilt = SuperDropResumeRules.Rebuild(saved, [[0L, 9L]], SuperDropNameRules.Windows, 0)!.Value;
        Assert.Equal(9, rebuilt.List.SizeOf(0));
        saved.Parts[0] = saved.Parts[0].Replace("a.txt", "../a.txt");
        Assert.Null(SuperDropResumeRules.Rebuild(saved, [], SuperDropNameRules.Windows, 0));
        saved.Offer = "{";
        Assert.Null(SuperDropResumeRules.Rebuild(saved, [], SuperDropNameRules.Windows, 0));
    }

    // MARK: roads

    [Fact]
    public void RanksSystemTypesAndWhatIsShownAreTheSamples()
    {
        var ranks = SuperDropSamples.Load("roads.json").GetProperty("ranks");
        foreach (var kind in Enum.GetValues<SuperDropRoadKind>())
            Assert.Equal(ranks.GetProperty(SuperDropRoads.Token(kind)).GetInt32(), (int)kind);
        var types = 0;
        foreach (var v in SuperDropSamples.Section("roads.json", "system_types"))
        {
            var type = Enum.Parse<SuperDropSystemType>(v.GetProperty("system").GetString()!, true);
            Assert.Equal(v.GetProperty("kind").GetString(), SuperDropRoads.Token(SuperDropRoads.KindOf(type)));
            types++;
        }
        Assert.Equal(5, types);
        var shown = 0;
        foreach (var v in SuperDropSamples.Section("roads.json", "shown"))
        {
            var roads = v.GetProperty("roads").EnumerateArray().Select(e => new SuperDropRoad(SuperDropRoads.FromToken(e.GetString()!)!.Value)).ToList();
            var name = v.GetProperty("name").GetString();
            Assert.True((v.GetProperty("best").GetString()) == (SuperDropRoads.Best(roads) is { } b ? SuperDropRoads.Token(b) : null), name);
            Assert.True((v.GetProperty("shown").GetString()) == (SuperDropRoads.Shown(roads) is { } s ? SuperDropRoads.Token(s) : null), name);
            Assert.Equal(v.GetProperty("order").EnumerateArray().Select(e => e.GetString()), SuperDropRoads.Ordered(roads).Select(r => SuperDropRoads.Token(r.Kind)));
            shown++;
        }
        Assert.Equal(6, shown);
        Assert.Equal("12 MB/s over Cable", SuperDropRoads.Line("12 MB/s", SuperDropRoadKind.Cable));
        Assert.Equal("12 MB/s", SuperDropRoads.Line("12 MB/s", SuperDropRoadKind.Other));
        Assert.Equal("12 MB/s", SuperDropRoads.Line("12 MB/s", null));
    }

    [Fact]
    public void TheSameKindOfRoadOnTwoAdaptersKeepsTheOrderTheSystemGave()
    {
        var roads = new[] { new SuperDropRoad(SuperDropRoadKind.Wifi, "w1"), new SuperDropRoad(SuperDropRoadKind.Cable, "e2"), new SuperDropRoad(SuperDropRoadKind.Cable, "e1"), new SuperDropRoad(SuperDropRoadKind.Wifi, "w1") };
        Assert.Equal(["e2", "e1", "w1"], SuperDropRoads.Ordered(roads).Select(r => r.Name));
    }

    // MARK: governor

    [Fact]
    public void TheGovernorAddsALineAfterHalfASecondAndKeepsItOnlyIfTheSpeedGrew()
    {
        var g = new SuperDropLineGovernor();
        Assert.Equal(SuperDropGovernorDecision.Hold, g.Tick(0, 1, 0, 100, 10_000_000));
        Assert.Equal(SuperDropGovernorDecision.Hold, g.Tick(0.4, 1, 400, 100, 10_000_000));
        Assert.Equal(SuperDropGovernorDecision.Add, g.Tick(0.6, 1, 600, 100, 10_000_000));
        g.LineAdded(0.6, 600);
        Assert.Equal(SuperDropGovernorDecision.Hold, g.Tick(1.2, 2, 1_200, 100, 10_000_000));
        // the speed was 1000 B/s before; 1,150 B/s after the second line is a gain over 10 %: keep it and add the next
        Assert.Equal(SuperDropGovernorDecision.Add, g.Tick(1.7, 2, 600 + 1_265, 100, 10_000_000));
        g.LineAdded(1.7, 1_865);
        // the third line brought nothing: take it away and settle
        Assert.Equal(SuperDropGovernorDecision.DropLast, g.Tick(2.8, 3, 1_865 + 1_265, 100, 10_000_000));
        Assert.True(g.Settled);
        Assert.Equal(SuperDropGovernorDecision.Hold, g.Tick(5, 2, 100_000, 100, 10_000_000));
        g.Reset(6, 100_000);
        Assert.False(g.Settled);
    }

    [Fact]
    public void TheGovernorNeverAddsWithNothingToBeginOrNearlyDoneOrPastFourLines()
    {
        var g = new SuperDropLineGovernor();
        g.Tick(0, 1, 0, 0, 1_000_000);
        Assert.Equal(SuperDropGovernorDecision.Hold, g.Tick(1, 1, 1000, 0, 1_000_000));    // no file left to begin
        var g2 = new SuperDropLineGovernor();
        g2.Tick(0, 1, 0, 5, 100);
        Assert.Equal(SuperDropGovernorDecision.Hold, g2.Tick(1, 1, 1000, 5, 500));         // half a second of work left
        var g3 = new SuperDropLineGovernor(maxLines: 1);
        g3.Tick(0, 1, 0, 5, 1_000_000);
        Assert.Equal(SuperDropGovernorDecision.Hold, g3.Tick(2, 1, 5000, 5, 1_000_000));
        var g4 = new SuperDropLineGovernor();
        g4.Tick(0, 4, 0, 5, 1_000_000);
        Assert.Equal(SuperDropGovernorDecision.Hold, g4.Tick(2, 4, 5000, 5, 1_000_000));
        Assert.Equal(4, new SuperDropLineGovernor(9).MaxLines);
    }

    // MARK: work list

    [Fact]
    public void TheWorkListGivesEachFileOnceAndAFileFromALostLineFirst()
    {
        var work = new SuperDropWorkList([false, true, true, false, true, true], first: 0);
        Assert.Equal(4, work.Unstarted);
        Assert.Equal(1, work.Take());
        Assert.Equal(2, work.Take());
        work.GiveBack(1);
        work.GiveBack(1);
        Assert.Equal(3, work.Unstarted);
        Assert.Equal(1, work.Take());
        work.Skip(5);
        Assert.Equal(4, work.Take());
        Assert.Null(work.Take());
        Assert.True(work.IsEmpty);
        var resumed = new SuperDropWorkList([true, true, true], first: 2);
        Assert.Equal(2, resumed.Take());
        Assert.Null(resumed.Take());
    }

    [Fact]
    public async Task TheWorkListNeverGivesAFileTwiceUnderPressure()
    {
        var work = new SuperDropWorkList(Enumerable.Repeat(true, 5000).ToList());
        var seen = new System.Collections.Concurrent.ConcurrentBag<int>();
        await Task.WhenAll(Enumerable.Range(0, 4).Select(_ => Task.Run(() => { while (work.Take() is { } i) seen.Add(i); })));
        Assert.Equal(5000, seen.Distinct().Count());
        Assert.Equal(5000, seen.Count);
    }

    // MARK: lane registry

    private sealed class Host : ISuperDropLaneHost;

    [Fact]
    public void OnlyTheRightComputerWithTheRightTokenJoinsAndOnlyInFreeLanes()
    {
        var reg = new SuperDropLaneRegistry();
        var host = new Host();
        var token = SuperDropLaneRegistry.NewToken();
        Assert.Equal(32, token.Length);
        reg.Register(Transfer, token, A, host);
        Assert.Equal(SuperDropJoinKind.Refused, reg.Join(Transfer, token, B).Kind);                         // another computer
        Assert.Equal(SuperDropJoinKind.Refused, reg.Join(Transfer, new string('0', 32), A).Kind);           // another token
        Assert.Equal(SuperDropJoinKind.Refused, reg.Join(Transfer, token[..31], A).Kind);                  // a short one
        Assert.Equal(SuperDropJoinKind.Refused, reg.Join("f".PadLeft(32, 'f'), token, A).Kind);              // another transfer
        var lanes = Enumerable.Range(0, 3).Select(_ => reg.Join(Transfer, token, A)).ToList();
        Assert.All(lanes, l => Assert.Equal(SuperDropJoinKind.Joined, l.Kind));
        Assert.Equal([1, 2, 3], lanes.Select(l => l.Lane));
        Assert.Equal(SuperDropJoinKind.Refused, reg.Join(Transfer, token, A).Kind);                         // a fifth line
        reg.Leave(Transfer, 2, host);
        Assert.Equal(2, reg.Join(Transfer, token, A).Lane);
        reg.Unregister(Transfer, new Host());                                                              // not the session that registered it
        Assert.Equal(4, reg.Count(Transfer));
        reg.Unregister(Transfer, host);
        Assert.Equal(SuperDropJoinKind.Refused, reg.Join(Transfer, token, A).Kind);                         // a finished transfer
    }

    [Fact]
    public void ACapOfOneAcceptsNoExtraLine()
    {
        var reg = new SuperDropLaneRegistry();
        reg.Register(Transfer, "t", A, new Host(), cap: 1);
        Assert.Equal(SuperDropJoinKind.Refused, reg.Join(Transfer, "t", A).Kind);
        Assert.True(SuperDropLaneRegistry.SameToken("abc", "abc"));
        Assert.False(SuperDropLaneRegistry.SameToken("abc", "abcd"));
        Assert.False(SuperDropLaneRegistry.SameToken("abc", "abd"));
    }

    [Fact]
    public void OfferWordsAreThePlainOnes()
    {
        var offer = new SuperDropMessage.Offer(Transfer, 4, 1, 10, 3, [new("Photos", true), new("a\u202Eb.txt"), new("notes.txt")]);
        Assert.Equal("5 items", SuperDropOfferText.What(offer));
        Assert.Equal("“Anna” wants to send you 5 items", SuperDropOfferText.Question("Anna", offer));
        Assert.Equal("Photos, ab.txt, notes.txt", SuperDropOfferText.NameList(offer));
        Assert.Equal("Photos and 2 more", SuperDropOfferText.NameList(offer, 1));
        Assert.Equal("a file", SuperDropOfferText.What(new SuperDropMessage.Offer(Transfer, 1, 0, 3, 1, [new("a")])));
        Assert.Equal("File", SuperDropOfferText.SafeName("dir/..."[..0] + "..."[..0] + "./"));
        Assert.Null(SuperDropOfferText.Links(0));
        Assert.Equal("1 link was not sent", SuperDropOfferText.Links(1));
        Assert.Equal("2 links were not sent", SuperDropOfferText.Links(2));
    }
}
