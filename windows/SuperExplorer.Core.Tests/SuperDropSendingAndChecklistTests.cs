using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

public class SuperDropSendingAndChecklistTests
{
    private static readonly DateTimeOffset Now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
    private static SuperDropId Id(byte b) => SuperDropId.FromBytes(Enumerable.Repeat(b, 20).ToArray());

    // ------------------------------------------------------------ the checklist

    private static SuperDropCheck Get(IEnumerable<SuperDropCheck> c, SuperDropCheckId id) => c.Single(x => x.Id == id);

    [Fact]
    public void TheWindowsChecklistIsInItsFixedOrderWithThePublicCheckAfterTheFirewall()
    {
        var checks = SuperDropDiagnosis.Checks(new());
        Assert.Equal([SuperDropCheckId.Running, SuperDropCheckId.Firewall, SuperDropCheckId.PublicNetwork, SuperDropCheckId.Network, SuperDropCheckId.Vpn,
            SuperDropCheckId.Visibility, SuperDropCheckId.Found, SuperDropCheckId.Versions], checks.Select(c => c.Id));
        Assert.DoesNotContain(checks, c => c.Id == SuperDropCheckId.LocalNetwork);
        Assert.Equal(SuperDropCheckStatus.Unknown, Get(checks, SuperDropCheckId.Found).Status); // "still looking" at 0 seconds
        var mac = SuperDropDiagnosis.Checks(new(), SuperDropPlatform.Mac);
        Assert.Equal(SuperDropCheckId.LocalNetwork, mac[1].Id);
        Assert.DoesNotContain(mac, c => c.Id == SuperDropCheckId.PublicNetwork);
        Assert.Equal("Super Drop is running on this Mac.", mac[0].Sentence);
    }

    [Fact]
    public void EachProblemHasItsSentenceAndAtMostOneButton()
    {
        var f = new SuperDropDiagnosisFacts
        {
            Running = SuperDropFact.No, NotRunningReason = "The key is damaged.", FirewallBlocks = SuperDropFact.Yes, PublicNetwork = SuperDropFact.Yes,
            OnNetwork = SuperDropFact.Yes, VpnOn = SuperDropFact.Yes, Visibility = SuperDropVisibility.Trusted,
        };
        var c = SuperDropDiagnosis.Checks(f);
        Assert.Equal("Super Drop isn’t running on this PC.", Get(c, SuperDropCheckId.Running).Sentence);
        Assert.Equal(["The key is damaged."], Get(c, SuperDropCheckId.Running).Details);
        Assert.Equal("Windows Firewall blocks Super Drop on this network.", Get(c, SuperDropCheckId.Firewall).Sentence);
        Assert.Equal(SuperDropFix.OpenFirewallSettings, Get(c, SuperDropCheckId.Firewall).Fix);
        Assert.Equal("This network is set to Public, which keeps other computers from seeing this PC.", Get(c, SuperDropCheckId.PublicNetwork).Sentence);
        Assert.Equal(SuperDropFix.OpenNetworkSettings, Get(c, SuperDropCheckId.PublicNetwork).Fix);
        Assert.Equal(SuperDropFix.ChangeVisibility, Get(c, SuperDropCheckId.Visibility).Fix);
        Assert.Equal("Change Who Can See This PC", SuperDropFix.ChangeVisibility.Title());
        Assert.Equal("This PC only shows itself to computers you trust on this network.", Get(c, SuperDropCheckId.Visibility).Sentence);
        Assert.Null(Get(c, SuperDropCheckId.Vpn).Fix);
        Assert.Equal(SuperDropCheckId.Running, SuperDropDiagnosis.FirstProblem(c)!.Id);
    }

    [Fact]
    public void ARuleThatBlocksTheProgramIsDetectedEvenWithTheFirewallOtherwiseFine()
    {
        var c = SuperDropDiagnosis.Checks(new() { FirewallRuleBlocks = SuperDropFact.Yes });
        var fw = Get(c, SuperDropCheckId.Firewall);
        Assert.Equal(SuperDropCheckStatus.Problem, fw.Status);
        Assert.Contains("rule blocks Super Drop", fw.Sentence);
        Assert.Equal(SuperDropFix.OpenFirewallSettings, fw.Fix);
        Assert.Equal(SuperDropCheckStatus.Ok, Get(SuperDropDiagnosis.Checks(new()), SuperDropCheckId.Firewall).Status);
    }

    [Fact]
    public void CantTellIsNeverAnError()
    {
        var u = SuperDropFact.Unknown;
        var c = SuperDropDiagnosis.Checks(new() { Running = u, FirewallBlocks = u, PublicNetwork = u, OnNetwork = u, VpnOn = u });
        foreach (var id in new[] { SuperDropCheckId.Running, SuperDropCheckId.Firewall, SuperDropCheckId.PublicNetwork, SuperDropCheckId.Network, SuperDropCheckId.Vpn })
            Assert.Equal(SuperDropCheckStatus.Unknown, Get(c, id).Status);
        Assert.Equal("Can’t tell what the firewall does.", Get(c, SuperDropCheckId.Firewall).Sentence);
        Assert.Equal("Can’t tell whether this PC is on a network.", Get(c, SuperDropCheckId.Network).Sentence);
    }

    [Fact]
    public void FoundIsHeldBackOnlyByRunningAndNetworkAndNamesTheCheck()
    {
        var held = Get(SuperDropDiagnosis.Checks(new() { OnNetwork = SuperDropFact.No }), SuperDropCheckId.Found);
        Assert.Equal(SuperDropCheckStatus.Unknown, held.Status);
        Assert.Equal("Not checked yet. Fix “A network” first.", held.Sentence);
        Assert.Equal("Not checked yet. Fix “Super Drop is running” first.", Get(SuperDropDiagnosis.Checks(new() { Running = SuperDropFact.No }), SuperDropCheckId.Found).Sentence);
        // a firewall, a VPN, the network type and the visibility never hold it back
        var independent = new SuperDropDiagnosisFacts { FirewallBlocks = SuperDropFact.Yes, VpnOn = SuperDropFact.Yes, PublicNetwork = SuperDropFact.Yes, Visibility = SuperDropVisibility.Nobody, SecondsLooking = 20 };
        var found = Get(SuperDropDiagnosis.Checks(independent), SuperDropCheckId.Found);
        Assert.Equal(SuperDropCheckStatus.Problem, found.Status);
        Assert.StartsWith("No other computer has answered on this network.", found.Sentence);
        Assert.Equal(SuperDropFix.ConnectByAddress, found.Fix);
        Assert.Equal("Not checked yet. Fix “Local Network access” first.",
            Get(SuperDropDiagnosis.Checks(new() { LocalNetworkAllowed = SuperDropFact.No }, SuperDropPlatform.Mac), SuperDropCheckId.Found).Sentence);
    }

    [Fact]
    public void FoundWaitsFifteenSecondsThenSaysGuestNetworkAndSeesComputers()
    {
        Assert.Equal("Still looking for other computers…", Get(SuperDropDiagnosis.Checks(new() { SecondsLooking = 14.9 }), SuperDropCheckId.Found).Sentence);
        Assert.Equal(SuperDropCheckStatus.Problem, Get(SuperDropDiagnosis.Checks(new() { SecondsLooking = 15 }), SuperDropCheckId.Found).Status);
        Assert.Equal(SuperDropCheckStatus.Ok, Get(SuperDropDiagnosis.Checks(new() { SawComputer = true }), SuperDropCheckId.Found).Status);
        Assert.Equal(SuperDropCheckStatus.Ok, Get(SuperDropDiagnosis.Checks(new() { ComputersOnMap = 2 }), SuperDropCheckId.Found).Status);
        var one = Get(SuperDropDiagnosis.Checks(new() { ComputersOnMap = 1, Unreachable = ["ANNA-PC"] }), SuperDropCheckId.Found);
        Assert.StartsWith("“ANNA-PC” is on the map, but this PC can’t connect to it. Guest networks", one.Sentence);
        var two = Get(SuperDropDiagnosis.Checks(new() { ComputersOnMap = 2, Unreachable = ["A", "B"] }), SuperDropCheckId.Found);
        Assert.StartsWith("2 computers are on the map, but this PC can’t connect to them.", two.Sentence);
        Assert.Equal(SuperDropCheckStatus.Ok, Get(SuperDropDiagnosis.Checks(new() { ComputersOnMap = 3, Unreachable = ["A"] }), SuperDropCheckId.Found).Status);
    }

    [Fact]
    public void VersionsListEveryComputerAndOfferUpdatesOnlyWhenThisPcIsBehind()
    {
        var older = new SuperDropIncompatibleComputer("A", new(new(SuperDropCompatibilityKind.PeerNeedsUpdate), "1.0"));
        var newer = new SuperDropIncompatibleComputer("B", new(new(SuperDropCompatibilityKind.ThisNeedsUpdate)));
        Assert.Equal(SuperDropCheckStatus.Ok, Get(SuperDropDiagnosis.Checks(new()), SuperDropCheckId.Versions).Status);
        var onlyOlder = Get(SuperDropDiagnosis.Checks(new() { Incompatible = [older] }), SuperDropCheckId.Versions);
        Assert.Null(onlyOlder.Fix);
        var both = Get(SuperDropDiagnosis.Checks(new() { Incompatible = [older, newer] }), SuperDropCheckId.Versions);
        Assert.Equal(SuperDropFix.CheckForUpdates, both.Fix);
        Assert.Single(both.Details);
        Assert.Equal("This PC needs an update to work with B.", both.Details[0]);
    }

    // ------------------------------------------------------------ the menu list

    [Fact]
    public void TheMenuListIsTrustedFirstThenOthersThenGreyAndBlockedNever()
    {
        var c = new[]
        {
            new SuperDropMenuList.Candidate(Id(1), "zeta", IsTrusted: true),
            new SuperDropMenuList.Candidate(Id(2), "Émile"),
            new SuperDropMenuList.Candidate(Id(3), "alpha", IsTrusted: true),
            new SuperDropMenuList.Candidate(Id(4), "bob", IsBlocked: true),
            new SuperDropMenuList.Candidate(Id(5), "away", IsTrusted: true, LastSeen: Now),
            new SuperDropMenuList.Candidate(Id(6), "ELLE"),
            new SuperDropMenuList.Candidate(Id(7), "ellf"),
        };
        var r = SuperDropMenuList.Build(c);
        Assert.Equal(["alpha", "zeta", "ELLE", "ellf", "Émile", "away"], r.Entries.Select(e => e.Name));
        Assert.Equal(["alpha", "zeta"], r.Entries.Where(e => e.IsTrusted && e.IsEnabled).Select(e => e.Name));
        Assert.False(r.Entries.Last().IsEnabled);
        Assert.Equal(5, r.Choosable.Count);
        Assert.Equal(0, r.Hidden);
        Assert.True(r.OffersOthers);
        Assert.True(SuperDropMenuList.Build([]).IsEmpty);
        Assert.False(SuperDropMenuList.Build([]).OffersOthers);
    }

    [Fact]
    public void TheMenuHoldsTwelveAndTheRestAreHidden()
    {
        var many = Enumerable.Range(0, 20).Select(i => new SuperDropMenuList.Candidate(Id((byte)i), $"pc{i:00}")).ToList();
        var r = SuperDropMenuList.Build(many);
        Assert.Equal(12, r.Entries.Count);
        Assert.Equal(8, r.Hidden);
        var s = SuperDropMenuList.Build(many, SuperDropMenuList.SidebarCap);
        Assert.Equal(8, s.Entries.Count);
        Assert.Equal(12, s.Hidden);
    }

    [Fact]
    public void SendableItemsAreDedupedWithoutCase()
    {
        var items = SuperDropSendable.Items([@"C:\a\Report.pdf", @"c:\A\report.pdf", @"C:\gone", @"C:\a\dir"], p => !p.EndsWith("gone"));
        Assert.Equal([@"C:\a\Report.pdf", @"C:\a\dir"], items);
    }

    [Fact]
    public void TheChooseStripWords()
    {
        Assert.Equal("Choose a computer to send “Report.pdf”", SuperDropSendText.ChooseStrip(["Report.pdf"]));
        Assert.Equal("Choose a computer to send 3 items", SuperDropSendText.ChooseStrip(["a", "b", "c"]));
        Assert.Equal("“ANNA-PC” can’t be reached right now", SuperDropSendText.CantReach("ANNA-PC"));
        Assert.Equal("“ANNA-PC” is blocked", SuperDropSendText.IsBlocked("ANNA-PC"));
    }

    // ------------------------------------------------------------ history

    private static SuperDropHistoryEntry Entry(string id, int days, SuperDropOutcome outcome = SuperDropOutcome.Sent, string[]? names = null, string[]? paths = null, long size = 0) =>
        new(id, Now.AddDays(days), SuperDropDirection.Sent, outcome, null, "ANNA-PC", names ?? ["Report.pdf"], size, null, paths);

    [Fact]
    public void TheHistoryKeepsTheLastHundredAndReplacesBySameTransfer()
    {
        var file = new SuperDropHistoryFile();
        for (var i = 0; i < 130; i++) file.Record(Entry("t" + i, i));
        Assert.Equal(100, file.Entries.Count);
        Assert.DoesNotContain(file.Entries, e => e.Id == "t29");
        file.Record(Entry("t129", 129, SuperDropOutcome.Failed));
        Assert.Equal(100, file.Entries.Count);
        Assert.Equal(SuperDropOutcome.Failed, file.Entries.Single(e => e.Id == "t129").Outcome);
    }

    [Fact]
    public void ADamagedHistoryKeepsTheGoodLinesAndDropsBadDates()
    {
        var file = new SuperDropHistoryFile();
        file.Record(Entry("good", 0, names: ["a"]));
        var json = file.ToJson().Replace("\"entries\":[", "\"entries\":[{\"id\":\"bad\",\"date\":1e300,\"direction\":\"sent\",\"outcome\":\"sent\"},"
            + "{\"id\":\"old\",\"date\":5,\"direction\":\"sent\",\"outcome\":\"sent\"},{\"id\":\"x\",\"date\":2000000000,\"direction\":\"up\",\"outcome\":\"sent\"},{\"id\":\"\",\"date\":2000000000,\"direction\":\"sent\",\"outcome\":\"sent\"},7,");
        var read = SuperDropHistoryFile.FromJson(json);
        Assert.Equal(["good"], read.Entries.Select(e => e.Id));
        Assert.Empty(SuperDropHistoryFile.FromJson("garbage").Entries);
        Assert.Empty(SuperDropHistoryFile.FromJson("{\"entries\":3}").Entries);
        Assert.True(SuperDropHistoryEntry.IsSaneDate(2e9));
        Assert.False(SuperDropHistoryEntry.IsSaneDate(double.NaN));
        Assert.False(SuperDropHistoryEntry.IsSaneDate(7_258_118_401));
    }

    [Fact]
    public void TwoProgramsTwoFilesMergedByDateAndClearHidesTheOthersOlderEntries()
    {
        var files = new SuperDropMemoryFiles();
        var app = new SuperDropHistoryStore(files, isApp: true);
        var helper = new SuperDropHistoryStore(files, isApp: false);
        app.Record(Entry("a1", 1));
        helper.Record(Entry("h1", 2));
        helper.Record(Entry("a1", 3, SuperDropOutcome.Failed)); // the same transfer in both: shown once, the newer record
        Assert.Equal(["a1", "h1"], app.Merged().Select(e => e.Id));
        Assert.Equal(SuperDropOutcome.Failed, app.Merged()[0].Outcome);
        var helperFile = files.Read(SuperDropHistoryStore.HelperName);
        app.Clear(Now.AddDays(5));
        Assert.Empty(helper.Merged());
        Assert.Equal(helperFile, files.Read(SuperDropHistoryStore.HelperName)); // never writes the other's file
        helper.Record(Entry("h2", 6));
        Assert.Equal(["h2"], app.Merged().Select(e => e.Id));
    }

    [Fact]
    public void TheHistoryWords()
    {
        var one = Entry("1", 0, names: ["Report.pdf"]);
        var many = Entry("2", 0, SuperDropOutcome.Failed, ["Photos", "b", "c"], size: 1_200_000_000) with { };
        Assert.Equal("Report.pdf", SuperDropHistoryText.Summary(one));
        Assert.Equal("Photos and 2 more · 1.2 GB", SuperDropHistoryText.Summary(many));
        Assert.Equal("To ANNA-PC", SuperDropHistoryText.Peer(one));
        Assert.Equal("Failed", SuperDropHistoryText.Outcome(many));
        var failed = new SuperDropHistoryEntry("3", Now, SuperDropDirection.Received, SuperDropOutcome.Failed, null, "", ["x"], 0, "Not enough space");
        Assert.Equal("Failed — Not enough space", SuperDropHistoryText.Outcome(failed));
        Assert.Equal("From another computer", SuperDropHistoryText.Peer(failed));
        Assert.Equal("No answer", SuperDropHistoryText.Outcome(Entry("4", 0, SuperDropOutcome.NoAnswer)));
        var nasty = new SuperDropHistoryEntry("5", Now, SuperDropDirection.Sent, SuperDropOutcome.Sent, null, "ev\u202eil\nname", [new string('x', 300)], 0);
        Assert.Equal("evil name", nasty.PeerName);
        Assert.Equal(120, nasty.Names[0].Length);
    }

    [Fact]
    public void ShowInExplorerShowsTheFolderOfTheFirstItemThatIsStillThere()
    {
        var e = Entry("1", 0, paths: [@"C:\x\gone.txt", @"C:\y\a.txt", @"C:\y\b.txt", @"C:\z\c.txt"]);
        var plan = SuperDropShowPlan.Make(e, p => !p.EndsWith("gone.txt"));
        Assert.Equal(@"C:\y", plan.Folder);
        Assert.Equal([@"C:\y\a.txt", @"C:\y\b.txt"], plan.Selected);
        Assert.Equal(1, plan.Missing);
        var none = SuperDropShowPlan.Make(e, _ => false);
        Assert.True(none.AllGone);
        Assert.False(none.IsPossible);
    }

    // ------------------------------------------------------------ the question and the notification

    [Fact]
    public void TheFirstThingThatLeavesOpenWins()
    {
        // all orders of three events: answer accept, answer decline, expire: exactly one counts
        var events = new Func<SuperDropQuestionState, bool>[]
        {
            q => q.Answer(SuperDropAnswer.Accept, SuperDropAnswerRoute.Card),
            q => q.Answer(SuperDropAnswer.Decline, SuperDropAnswerRoute.Notification),
            q => q.Expire(),
            q => q.Withdraw(),
        };
        var perms = Permutations(Enumerable.Range(0, 4).ToList()).ToList();
        Assert.Equal(24, perms.Count);
        foreach (var order in perms)
        {
            var q = new SuperDropQuestionState();
            var counted = order.Count(i => events[i](q));
            Assert.Equal(1, counted);
            Assert.False(q.IsOpen);
        }
    }

    private static IEnumerable<List<int>> Permutations(List<int> items)
    {
        if (items.Count <= 1) { yield return items; yield break; }
        foreach (var i in items)
            foreach (var rest in Permutations(items.Where(x => x != i).ToList()))
                yield return [i, .. rest];
    }

    [Fact]
    public void AQuestionWithNoRoomCannotBeAnswered()
    {
        var q = new SuperDropQuestionState(hasRoom: false);
        Assert.False(q.Answer(SuperDropAnswer.Accept, SuperDropAnswerRoute.Card));
        Assert.True(q.IsOpen);
        Assert.True(q.Withdraw());
        var a = new SuperDropQuestionState();
        Assert.True(a.Answer(SuperDropAnswer.Decline, SuperDropAnswerRoute.Menu));
        Assert.Equal(SuperDropAnswer.Decline, a.Answered);
        Assert.Equal(SuperDropAnswerRoute.Menu, a.Route);
    }

    [Fact]
    public void NotificationLinesNeverPreviewAndNeverTrustAStranger()
    {
        var q = new SuperDropQuestionInfo("t1", Id(1).Text, "Maya’s PC", "Report.pdf", 2_400_000, "a file", "482 913");
        var n = SuperDropNotificationContent.Question(q);
        Assert.Equal("“Maya’s PC” wants to send you a file", n.Title);
        Assert.Equal("Report.pdf · 2.4 MB\nCode 482 913 — check that Maya’s PC shows the same", n.Body);
        Assert.Equal(SuperDropNotificationCategory.Question, n.Category);
        Assert.True(n.Sound);
        Assert.Equal(["Accept", "Decline"], SuperDropNotificationCategory.Actions(n.Category).Select(a => a.Title));
        var trusted = SuperDropNotificationContent.Question(q with { Trusted = true, Lookalike = "" });
        Assert.Equal("Report.pdf · 2.4 MB\nA computer you trust", trusted.Body);
        var look = SuperDropNotificationContent.Question(q with { Lookalike = "Office" });
        Assert.Contains("Not the Office you trust", look.Body);
        Assert.Equal("Join", SuperDropNotificationCategory.Actions(SuperDropNotificationCategory.Wifi)[0].Title);
        Assert.Equal("“Maya” wants to share the Wi-Fi “Home”", SuperDropNotificationContent.WifiShare("w", "Maya", "p", "Home", "123 456").Title);
        Assert.Equal("Code 123 456", SuperDropNotificationContent.WifiShare("w", "Maya", "p", "Home", "123 456").Body);
    }

    [Fact]
    public void OneLineMakesANameSafeAndShort()
    {
        Assert.Equal("evil name", SuperDropNotificationText.OneLine("ev\u202eil\r\n\t name"));
        Assert.Equal("", SuperDropNotificationText.OneLine("\u202e \n"));
        var cut = SuperDropNotificationText.OneLine(new string('x', 100));
        Assert.Equal(60, cut.Length);
        Assert.EndsWith("…", cut);
        Assert.Equal("a…", SuperDropNotificationText.OneLine("a b", 2).Replace("a …", "a…"));
        Assert.Equal("é\u0301é", SuperDropNotificationText.OneLine("é\u0301é")); // a letter with its accent counts once
    }

    [Fact]
    public void TheBadgeAndTheNotificationRules()
    {
        Assert.Equal("", SuperDropNotificationRules.Badge(0));
        Assert.Equal("7", SuperDropNotificationRules.Badge(7));
        Assert.Equal("99", SuperDropNotificationRules.Badge(99));
        Assert.Equal("99+", SuperDropNotificationRules.Badge(100));
        Assert.Equal(SuperDropNotificationLine.Allow, SuperDropNotificationRules.Line(SuperDropNotificationAuthorization.NotDetermined, false));
        Assert.Equal(SuperDropNotificationLine.Denied, SuperDropNotificationRules.Line(SuperDropNotificationAuthorization.Denied, false));
        Assert.Equal(SuperDropNotificationLine.None, SuperDropNotificationRules.Line(SuperDropNotificationAuthorization.Denied, true));
        Assert.Equal(SuperDropNotificationLine.None, SuperDropNotificationRules.Line(SuperDropNotificationAuthorization.Allowed, false));
        Assert.False(SuperDropNotificationRules.ShowBanner(true));
        Assert.True(SuperDropNotificationRules.NotifyOutcome(false, true));
        Assert.False(SuperDropNotificationRules.NotifyOutcome(true, true));
        Assert.Equal("2.4 MB", SuperDropSizeText.Format(2_400_000));
        Assert.Equal("184 KB", SuperDropSizeText.Format(184_000));
        Assert.Equal("812 bytes", SuperDropSizeText.Format(812));
        Assert.Equal("24 MB", SuperDropSizeText.Format(24_000_000));
    }
}
