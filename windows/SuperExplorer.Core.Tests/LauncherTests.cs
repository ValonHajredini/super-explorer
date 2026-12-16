using System.Diagnostics;

namespace SuperExplorer.Core.Tests;

public class LauncherTests
{
    private const string Home = @"C:\Users\me";

    private static LauncherItem App(string id, string? when = null) =>
        LauncherItem.App(@"C:\apps\" + id + ".exe", id, when == null ? null : LauncherShowWhen.Custom(when), id);

    private static LauncherSet Set(bool inherit, params string[] ids) => new(ids.Select(i => App(i)).ToList(), inherit);

    private static Dictionary<string, LauncherSet> Saved(params (string Folder, LauncherSet Set)[] sets) =>
        sets.ToDictionary(s => s.Folder, s => s.Set, PathUtil.Comparer);

    private static IReadOnlyList<LauncherItem> Defaults => [App("default-a"), App("default-b")];

    private static string[] Ids(IEnumerable<LauncherItem> items) => items.Select(i => i.Id).ToArray();

    // MARK: globs

    [Theory]
    [InlineData("*.sln", "App.SLN", true)]
    [InlineData("*.sln", "App.slnx", false)]
    [InlineData("package.json", "Package.JSON", true)]
    [InlineData("build.gradle*", "build.gradle.kts", true)]
    [InlineData("a?c", "abc", true)]
    [InlineData("a?c", "ac", false)]
    [InlineData("*a*b*", "xxaxxbxx", true)]
    [InlineData("*a*b*", "xxbxxaxx", false)]
    [InlineData("", "anything", false)]
    [InlineData("   ", "anything", false)]
    public void AGlobIsAnchoredAndIgnoresCase(string pattern, string name, bool expected) =>
        Assert.Equal(expected, LauncherGlob.Matches(pattern, name));

    [Fact]
    public void MatchedAnswersLikeMatchesForEveryShape()
    {
        string[] patterns = ["*.sln", "package.json", "build.gradle*", "a*b?c", "nothing.here", " "];
        string[] names = ["x.SLN", "Package.json", "build.gradle.kts", "aXXbYc", "readme.md", ".hidden"];
        var matched = LauncherGlob.Matched(patterns, names);
        foreach (var pattern in patterns)
            Assert.Equal(names.Any(n => LauncherGlob.Matches(pattern, n)), matched.Contains(pattern));
    }

    [Fact]
    public void AHostilePatternIsLinear()
    {
        var pattern = string.Concat(Enumerable.Repeat("*a", 30)) + "b";
        var clock = Stopwatch.StartNew();
        Assert.False(LauncherGlob.Matches(pattern, new string('a', 5000)));
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(5));
    }

    // MARK: show when

    [Fact]
    public void VisualStudioIsOfferedOnlyWhereThereIsASolutionOrProject()
    {
        var vs = LauncherDefaults.Candidate("vs")!;
        var item = new LauncherItem("vs", new LauncherAppKind(@"C:\vs\devenv.exe", "vs"), vs.Fit);
        var terminal = App("terminal");
        Assert.Equal(["terminal"], Ids(LauncherRules.Visible([terminal, item], ["notes.txt", "readme.md"])));
        Assert.Equal(["terminal", "vs"], Ids(LauncherRules.Visible([terminal, item], ["notes.txt", "App.sln"])));
        Assert.Equal(["terminal", "vs"], Ids(LauncherRules.Visible([terminal, item], ["Lib.CSPROJ"])));
    }

    [Fact]
    public void ShowWhenChoicesRoundTrip()
    {
        Assert.Equal(LauncherShowWhen.ChoiceKind.Always, LauncherShowWhen.Always.Choice.Kind);
        var preset = LauncherShowWhen.Has(LauncherWhenPreset.PackageJson.Patterns);
        Assert.Equal(LauncherWhenPreset.PackageJson, preset.Choice.Preset);
        var custom = LauncherShowWhen.Custom("*.go, go.mod");
        Assert.Equal(LauncherShowWhen.ChoiceKind.Custom, custom.Choice.Kind);
        Assert.Equal("*.go, go.mod", custom.PatternText);
        // switching to a preset and back to "Custom" loses nothing
        var back = LauncherShowWhen.From(LauncherShowWhen.ChoiceKind.Custom, null, custom);
        Assert.Equal(custom, back);
        Assert.True(LauncherShowWhen.From(LauncherShowWhen.ChoiceKind.Custom, null, LauncherShowWhen.Always).IsBlankPattern);
        Assert.True(LauncherShowWhen.Custom("  , ").IsBlankPattern);
        Assert.False(LauncherShowWhen.Custom("a").IsBlankPattern);
    }

    [Fact]
    public void ANamesAreOnlyAskedForWhenSomeItemIsConditional()
    {
        Assert.False(LauncherRules.NeedsNames([App("a")]));
        Assert.True(LauncherRules.NeedsNames([App("a"), App("b", "*.sln")]));
        Assert.Equal(["*.sln"], LauncherRules.Patterns([App("a"), App("b", "*.sln")]));
    }

    // MARK: which set applies

    [Fact]
    public void WithNothingSavedTheDefaultServesEverywhere()
    {
        var resolved = LauncherRules.Resolve(@"C:\Users\me\Projects\api", Saved(), Defaults, Home);
        Assert.True(resolved.IsDefault);
        Assert.Equal(["default-a", "default-b"], Ids(resolved.Items));
        Assert.Equal(["default-a", "default-b"], Ids(LauncherRules.Resolve(@"D:\data", Saved(), Defaults, Home).Items));
    }

    [Fact]
    public void TheNearestSavedSetWinsAndAFoldersOwnSetWinsWhateverItsInheritFlag()
    {
        var saved = Saved((@"C:\Users\me\Projects", Set(true, "outer")), (@"C:\Users\me\Projects\api", Set(false, "inner")));
        Assert.Equal(["inner"], Ids(LauncherRules.Resolve(@"C:\Users\me\Projects\api", saved, Defaults, Home).Items));
        // "this folder only" does not reach below it: the next ancestor that shares serves
        Assert.Equal(["outer"], Ids(LauncherRules.Resolve(@"C:\Users\me\Projects\api\src", saved, Defaults, Home).Items));
        Assert.Equal(["outer"], Ids(LauncherRules.Resolve(@"c:\USERS\me\projects\web", saved, Defaults, Home).Items));
        Assert.False(LauncherRules.Resolve(@"C:\Users\me\Projects\web", saved, Defaults, Home).IsDefault);
    }

    [Fact]
    public void ASetForThisFolderOnlyIsNeverUsedBelowIt()
    {
        var saved = Saved((@"C:\Users\me\Projects", Set(false, "only-here")));
        Assert.Equal(["only-here"], Ids(LauncherRules.Resolve(@"C:\Users\me\Projects", saved, Defaults, Home).Items));
        var below = LauncherRules.Resolve(@"C:\Users\me\Projects\api", saved, Defaults, Home);
        Assert.True(below.IsDefault);
        Assert.Equal(["default-a", "default-b"], Ids(below.Items));
    }

    [Fact]
    public void ASavedHomeSetReplacesTheDefaultAndServesOtherDrivesWhenShared()
    {
        var saved = Saved((Home, Set(true, "mine")));
        var resolved = LauncherRules.Resolve(@"D:\data", saved, Defaults, Home);
        Assert.Equal(["mine"], Ids(resolved.Items));
        Assert.False(resolved.IsDefault);
        // a home set for this folder only is never offered elsewhere
        var only = Saved((Home, Set(false, "mine")));
        Assert.Equal(["default-a", "default-b"], Ids(LauncherRules.Resolve(@"D:\data", only, Defaults, Home).Items));
    }

    [Fact]
    public void TheDefaultIsDerivedAndNeverInTheSavedSets()
    {
        var saved = Saved();
        _ = LauncherRules.Resolve(Home, saved, Defaults, Home);
        Assert.Empty(saved);
        Assert.Empty(new LauncherSettings().Sets);
    }

    [Fact]
    public void InheritedIsWhatAFolderUsesWithoutItsOwnSet()
    {
        var saved = Saved((@"C:\p", Set(true, "outer")), (@"C:\p\api", Set(true, "inner")));
        var inherited = LauncherRules.Inherited(@"C:\p\api", saved, Defaults, Home);
        Assert.Equal(["outer"], Ids(inherited.Items));
        Assert.Equal(@"C:\p", inherited.Folder);
    }

    [Fact]
    public void OnlyTheFirstNineHaveShortcuts() => Assert.Equal(9, LauncherRules.ShortcutCount);

    [Fact]
    public void TheTargetIsTheOneSelectedFolderElseThePanesFolder()
    {
        FileEntry Entry(string name, bool dir) => new() { Path = @"C:\p\" + name, Name = name, IsDirectory = dir };
        Assert.Equal(@"C:\p\api", LauncherRules.LaunchTarget(@"C:\p", [Entry("api", true)]));
        Assert.Equal(@"C:\p", LauncherRules.LaunchTarget(@"C:\p", [Entry("a.txt", false)]));
        Assert.Equal(@"C:\p", LauncherRules.LaunchTarget(@"C:\p", [Entry("a", true), Entry("b", true)]));
        Assert.Equal(@"C:\p", LauncherRules.LaunchTarget(@"C:\p", []));
    }

    // MARK: origin

    [Fact]
    public void TheOriginSaysWhereTheSetComesFrom()
    {
        var shared = new LauncherResolved(@"C:\Users\me\Projects", [], true, false);
        Assert.Equal("Set on Projects · used by all subfolders", LauncherOrigin.Label(@"C:\Users\me\Projects", shared).Text);
        Assert.Equal("Projects", LauncherOrigin.Label(@"C:\Users\me\Projects", shared).Name);
        Assert.Equal("Set on Projects · used by api-server › src › auth",
            LauncherOrigin.Label(@"C:\Users\me\Projects\api-server\src\auth", shared).Text);
        var only = new LauncherResolved(@"C:\Users\me\Projects", [], false, false);
        Assert.Equal("Set on this folder", LauncherOrigin.Label(@"C:\Users\me\Projects", only).Text);
        var root = new LauncherResolved(@"C:\", [], true, false);
        Assert.Equal(@"Set on C:\ · used by Users › me", LauncherOrigin.Label(@"C:\Users\me", root).Text);
        Assert.Equal("Set on Projects · used by all subfolders", LauncherOrigin.Label(@"D:\elsewhere", shared).Text);
    }

    // MARK: defaults

    [Fact]
    public void TheDefaultSetIsTheRankedAppsThatAreInstalledInRankOrder()
    {
        var installed = new HashSet<string> { "terminal", "vscode", "vs", "fork" };
        var items = LauncherDefaults.Items(c => installed.Contains(c.Id) ? @"C:\x\" + c.Id + ".exe" : null);
        Assert.Equal(["default:terminal", "default:vscode", "default:vs", "default:fork"], Ids(items));
        Assert.Contains("*.sln", items[2].ShowWhen.Patterns!);
        Assert.True(items[0].ShowWhen.IsAlways);
    }

    [Fact]
    public void PowerShellStandsInOnlyWhenThereIsNoWindowsTerminal()
    {
        string? Find(LauncherAppCandidate c) => c.Id is "terminal" or "powershell" or "vscode" ? @"C:\x\" + c.Id + ".exe" : null;
        Assert.Equal(["default:terminal", "default:vscode"], Ids(LauncherDefaults.Items(Find)));
        Assert.Equal(["default:powershell", "default:vscode"], Ids(LauncherDefaults.Items(c => c.Id == "terminal" ? null : Find(c))));
        Assert.Empty(LauncherDefaults.Items(_ => null));
    }

    [Fact]
    public void KnownProgramsAreRecognisedByName()
    {
        Assert.Equal("vscode", LauncherDefaults.CandidateForProgram(@"D:\tools\code.exe")!.Id);
        Assert.Null(LauncherDefaults.CandidateForProgram(@"D:\tools\mine.exe"));
        Assert.Contains("*.csproj", LauncherDefaults.SuggestedFit(@"C:\x\devenv.exe").Patterns!);
        Assert.True(LauncherDefaults.SuggestedFit(@"C:\x\mine.exe").IsAlways);
        Assert.Equal(LauncherStyle.WorkingDirectory, LauncherDefaults.Candidate("terminal")!.Style);
        Assert.All(LauncherDefaults.Candidates, c => Assert.DoesNotContain(@"C:\Users\", string.Concat(c.KnownPaths))); // no hard-coded user path
    }

    // MARK: settings file

    [Fact]
    public void SettingsRoundTripAndAreReadLeniently()
    {
        var settings = new LauncherSettings().With(@"C:\p", new LauncherSet(
        [
            LauncherItem.App(@"C:\x\Code.exe", "vscode", LauncherShowWhen.Has(["*.json"]), "a"),
            LauncherItem.Command("npm run dev", "dev server", id: "b"),
        ], false));
        var read = LauncherSettings.FromJson(settings.ToJson());
        var set = read.Sets[@"c:\P"];
        Assert.False(set.Inherit);
        Assert.Equal(["a", "b"], Ids(set.Items));
        Assert.Equal(@"C:\x\Code.exe", set.Items[0].AppPath);
        Assert.Equal("vscode", set.Items[0].AppId);
        Assert.Equal(["*.json"], set.Items[0].ShowWhen.Patterns);
        Assert.Equal("dev server", set.Items[1].CommandTitle);
        Assert.Equal("npm run dev", LauncherItem.Command("npm run dev").CommandTitle);

        var damaged = """
            { "sets": { "C:\\ok": { "items": [ {"kind":"app","appPath":"C:\\a.exe","id":"x"}, {"kind":"app","appPath":""}, {"kind":"command","command":"  "},
              {"kind":"weird"}, 5, {"kind":"app","appPath":"C:\\b.exe","id":"x"} ] },
              "relative": { "items": [] }, "C:\\bad": 7 } }
            """;
        var lenient = LauncherSettings.FromJson(damaged);
        Assert.Single(lenient.Sets);
        Assert.Equal(["x", "x-2"], Ids(lenient.Sets[@"C:\ok"].Items));
        Assert.True(lenient.Sets[@"C:\ok"].Inherit);
        Assert.Empty(LauncherSettings.FromJson("not json").Sets);
        Assert.Empty(LauncherSettings.FromJson(null).Sets);
    }

    // MARK: draft

    [Fact]
    public void AFolderWithoutASetOpensOnSameAsItsAncestor()
    {
        var saved = Saved((@"C:\p", Set(true, "outer")));
        var (draft, inherited) = LauncherDraft.Initial(@"C:\p\api", saved, Defaults, Home);
        Assert.Equal(LauncherDraft.SourceKind.Inherit, draft.Source);
        Assert.Equal(@"C:\p", inherited.Folder);
        Assert.Single(draft.Items);
        Assert.NotEqual("outer", draft.Items[0].Id); // a copy: editing it never touches the ancestor's set
        Assert.Equal(saved, draft.AppliedTo(saved, @"C:\p\api"));
    }

    [Fact]
    public void SavingCustomWritesTheSetAndSameAsRemovesIt()
    {
        var saved = Saved();
        var custom = new LauncherDraft(LauncherDraft.SourceKind.Custom, [App("mine")], Inherit: false);
        var after = custom.AppliedTo(saved, @"C:\p\api");
        Assert.Equal(["mine"], Ids(after[@"c:\p\API"].Items));
        Assert.False(after[@"C:\p\api"].Inherit);
        var (reopened, _) = LauncherDraft.Initial(@"C:\p\api", after, Defaults, Home);
        Assert.Equal(LauncherDraft.SourceKind.Custom, reopened.Source);
        Assert.False(reopened.Inherit);
        var reset = reopened with { Source = LauncherDraft.SourceKind.Inherit };
        Assert.Empty(reset.AppliedTo(after, @"C:\p\api"));
    }

    [Fact]
    public void SaveIsRefusedForABlankPatternOrABadCommand()
    {
        var blank = LauncherItem.App(@"C:\a.exe", null, LauncherShowWhen.Has([""]), "blank");
        var draft = new LauncherDraft(LauncherDraft.SourceKind.Custom, [App("ok"), blank]);
        Assert.Equal("blank", draft.BlankPatternItem?.Id);
        Assert.Null((draft with { Source = LauncherDraft.SourceKind.Inherit }).BlankPatternItem);
        var bad = new LauncherDraft(LauncherDraft.SourceKind.Custom, [LauncherItem.Command("a\nb", id: "c")]);
        Assert.Equal(LauncherCommand.Problem.NotOneLine, bad.BadCommand?.Problem);
    }

    [Fact]
    public void ItemsMoveByRowBySlotAndByOne()
    {
        LauncherItem[] items = [App("a"), App("b"), App("c"), App("d")];
        Assert.Equal(["b", "c", "a", "d"], Ids(LauncherDraft.Moved(items, "a", "c")));
        Assert.Equal(["a", "d", "b", "c"], Ids(LauncherDraft.Moved(items, "d", "b")));
        Assert.Same(items, LauncherDraft.Moved(items, "a", "a"));
        Assert.Equal(["b", "a", "c", "d"], Ids(LauncherDraft.MovedToSlot(items, "a", 2)));
        Assert.Equal(["d", "a", "b", "c"], Ids(LauncherDraft.MovedToSlot(items, "d", 0)));
        Assert.Same(items, LauncherDraft.MovedToSlot(items, "b", 1));
        Assert.Equal(["a", "c", "b", "d"], Ids(LauncherDraft.MovedBy(items, "b", 1)));
        Assert.Same(items, LauncherDraft.MovedBy(items, "a", -1));
        Assert.Same(items, LauncherDraft.MovedBy(items, "d", 1));
        Assert.Same(items, LauncherDraft.MovedBy(items, "nope", 1));
    }

    // MARK: bar fit

    private static LauncherBarFit.Pieces Pieces(int chips = 4, double origin = 300) =>
        new(Title: 60, ChipsFull: Enumerable.Repeat(100.0, chips).ToList(), ChipsIcon: Enumerable.Repeat(30.0, chips).ToList(),
            AddFull: 90, AddIcon: 30, Overflow: 30, Origin: origin);

    [Fact]
    public void WideEnoughShowsEverythingWithTheWholeOrigin()
    {
        var plan = LauncherBarFit.MakePlan(1200, Pieces());
        Assert.Equal(new LauncherBarFit.Plan(LauncherBarFit.Style.Full, true, 4, true, false, 300), plan);
    }

    [Fact]
    public void TheOriginIsCutThenLeavesBeforeAnythingElse()
    {
        // 60+8 + 4*100 + 90 + 4*6 = 582
        var cut = LauncherBarFit.MakePlan(582 + 8 + 150, Pieces());
        Assert.Equal(LauncherBarFit.Style.Full, cut.Style);
        Assert.Equal(150, cut.OriginWidth);
        var gone = LauncherBarFit.MakePlan(582 + 8 + 50, Pieces());
        Assert.Equal(LauncherBarFit.Style.Full, gone.Style);
        Assert.Equal(0, gone.OriginWidth);
        Assert.Equal(0, LauncherBarFit.MakePlan(582, Pieces()).OriginWidth);
    }

    [Fact]
    public void ThenTheButtonsLoseTheirNamesThenWaitInAMenuThenTheTitleLeaves()
    {
        // icons: 60+8 + 4*30 + 30 + 4*6 = 242
        var icons = LauncherBarFit.MakePlan(300, Pieces());
        Assert.Equal(new LauncherBarFit.Plan(LauncherBarFit.Style.Icons, true, 4, true, false, 0), icons);
        // 200: » beside three icons: 68 + 3*30 + 30 + 3*6 = 206 > 200; two icons: 68+60+30+12 = 170
        var menu = LauncherBarFit.MakePlan(200, Pieces());
        Assert.Equal(new LauncherBarFit.Plan(LauncherBarFit.Style.Icons, true, 2, false, true, 0), menu);
        var title = LauncherBarFit.MakePlan(80, Pieces()); // 68 + 30 > 80: no title; » and 1 icon: 30 + 30 + 6 = 66
        Assert.Equal(new LauncherBarFit.Plan(LauncherBarFit.Style.Icons, false, 1, false, true, 0), title);
        Assert.Equal(0, LauncherBarFit.MakePlan(10, Pieces()).VisibleChips);
    }

    [Fact]
    public void ThePlanNeverNeedsMoreThanTheRoomItIsGiven()
    {
        for (var width = 0; width <= 1400; width += 7)
            foreach (var chips in new[] { 0, 1, 3, 9 })
            {
                var p = Pieces(chips);
                var plan = LauncherBarFit.MakePlan(width, p);
                var chipWidths = plan.Style == LauncherBarFit.Style.Full ? p.ChipsFull : p.ChipsIcon;
                var used = chipWidths.Take(plan.VisibleChips).ToList();
                if (plan.ShowsAdd) used.Add(plan.Style == LauncherBarFit.Style.Full ? p.AddFull : p.AddIcon);
                if (plan.ShowsOverflow) used.Add(p.Overflow);
                var total = used.Sum() + 6 * Math.Max(0, used.Count - 1) + (plan.ShowsTitle ? p.Title + p.Gap : 0)
                    + (plan.OriginWidth > 0 ? plan.OriginWidth + p.Gap : 0);
                if (plan.ShowsOverflow && plan.VisibleChips == 0 && !plan.ShowsTitle && width < p.Overflow) continue; // nothing can fit
                Assert.True(total <= width + 0.001, $"{total} > {width} with {chips} chips: {plan}");
            }
    }

    // MARK: custom commands and launching

    [Theory]
    [InlineData("npm run dev", null)]
    [InlineData("", LauncherCommand.Problem.Empty)]
    [InlineData("   ", LauncherCommand.Problem.Empty)]
    [InlineData("a\nb", LauncherCommand.Problem.NotOneLine)]
    [InlineData("a\rb", LauncherCommand.Problem.NotOneLine)]
    [InlineData("a\u0007b", LauncherCommand.Problem.NotOneLine)]
    [InlineData("a\tb", null)]
    public void ACommandMustBeASingleLine(string command, LauncherCommand.Problem? expected) =>
        Assert.Equal(expected, LauncherCommand.ProblemWith(command));

    [Fact]
    public void ACommandThatIsTooLongIsRefused() =>
        Assert.Equal(LauncherCommand.Problem.TooLong, LauncherCommand.ProblemWith(new string('a', LauncherCommand.MaxLength + 1)));

    public static TheoryData<string> HostileNames => new()
    {
        "a&b", "a b", "$x", "%PATH%", "it's", "a;b", "a(b)c", "a^b", "a,b", "#hash", "@at", "a`b", "x=y", "a!b", "{curly}", "[square]", "tilde~1", "ünï çödé",
        "100%", "a%b%c", "$(Get-Date)", "a&&b", "a||b", "a & echo pwned",
    };

    [Theory]
    [MemberData(nameof(HostileNames))]
    public void TheFolderIsNeverPartOfAnyShellText(string name)
    {
        var folder = @"C:\work\" + name;
        var command = LauncherCommand.ForCommand("powershell.exe", "npm run dev", folder);
        Assert.Equal(folder, command.WorkingDirectory);
        Assert.DoesNotContain(command.Arguments, a => a.Contains(name, StringComparison.Ordinal));
        Assert.Equal(["-NoLogo", "-NoExit", "-Command", "npm run dev"], command.Arguments);

        // an app that wants the folder as an argument gets it as ONE argument, unchanged
        var app = LauncherCommand.ForApp(@"C:\x\Code.exe", LauncherStyle.FolderArgument, folder);
        Assert.Equal([folder], app.Arguments);
        Assert.Equal(folder, app.WorkingDirectory);
        // a terminal never gets the folder's name; Windows Terminal is told to use the working directory
        Assert.Equal(["-d", "."], LauncherCommand.ForApp(@"C:\x\wt.exe", LauncherStyle.WorkingDirectory, folder).Arguments);
        Assert.Empty(LauncherCommand.ForApp(@"C:\x\pwsh.exe", LauncherStyle.WorkingDirectory, folder).Arguments);
    }

    [Fact]
    public void ARealShellRunsTheCommandInsideTheFolderWhateverItIsCalled()
    {
        var shell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        if (!File.Exists(shell)) return;
        var root = Path.Combine(Path.GetTempPath(), "se-launcher-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            foreach (var name in new[] { "a&b", "a b", "$x", "%PATH%", "it's", "a;b", "a(b)c", "a^b", "a,b", "x=y", "$(Get-Date)", "a&&b", "a`b" })
            {
                var folder = Path.Combine(root, name);
                Directory.CreateDirectory(folder);
                var proof = Path.Combine(root, "proof-" + Guid.NewGuid().ToString("N") + ".txt");
                var plan = LauncherCommand.ForCommand(shell, $"Set-Content -LiteralPath '{proof}' -Value (Get-Location).ProviderPath -Encoding UTF8", folder, keepOpen: false);
                var start = new ProcessStartInfo(plan.Program) { WorkingDirectory = plan.WorkingDirectory, UseShellExecute = false, CreateNoWindow = true };
                foreach (var argument in plan.Arguments) start.ArgumentList.Add(argument);
                using (var process = Process.Start(start)!)
                    Assert.True(process.WaitForExit(60_000), $"the shell did not end for {name}");
                Assert.Equal(folder, File.ReadAllText(proof).Trim());
                Assert.False(File.Exists(Path.Combine(root, "pwned")));
            }
            Assert.Equal(13, Directory.GetDirectories(root).Length); // nothing else was made by a name taken as code
        }
        finally { Directory.Delete(root, true); }
    }
}
