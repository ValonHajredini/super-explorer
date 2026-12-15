using System.Diagnostics;
using System.Text;
using SuperExplorer.Core;

namespace SuperExplorer.Core.Tests;

/// <summary>w_26 · the command palette's pure rules (the Mac's K1 tests, as behaviour).</summary>
public class PaletteFuzzyTests
{
    /// <summary>The letters of the text a match highlights, as one string.</summary>
    private static string? Marked(string query, string text)
    {
        var elements = FuzzyMatch.Elements(text);
        return FuzzyMatch.Match(query, text) is { } r ? string.Concat(r.Indices.Select(i => elements[i])) : null;
    }

    private static int Score(string query, string text) => FuzzyMatch.Word(query, text)?.Score ?? int.MinValue;

    [Fact]
    public void MatchesASubsequenceIgnoringCaseAndAccents()
    {
        Assert.NotNull(FuzzyMatch.Word("nf", "New Folder"));
        Assert.NotNull(FuzzyMatch.Word("NEWF", "new folder"));
        Assert.NotNull(FuzzyMatch.Word("ubers", "Übersicht"));
        Assert.NotNull(FuzzyMatch.Word("cafe", "Café"));
        Assert.Null(FuzzyMatch.Word("fn", "New Folder")); // letters come in order
        Assert.Null(FuzzyMatch.Word("xyz", "New Folder"));
        Assert.Null(FuzzyMatch.Word("toolong", "tool"));
    }

    [Fact]
    public void LettersWithoutAnAccentOfTheirOwnAndDecomposedNames()
    {
        Assert.NotNull(FuzzyMatch.Word("orsted", "Ørsted"));
        Assert.NotNull(FuzzyMatch.Word("lodz", "Łódź"));
        Assert.NotNull(FuzzyMatch.Word("strasse", "Straße"));
        var composed = "Résumé.pdf";
        var decomposed = composed.Normalize(NormalizationForm.FormD);
        Assert.Equal("Résumé", Marked("resume", composed));
        Assert.Equal("Résumé", Marked("resume", decomposed)!.Normalize(NormalizationForm.FormC));
        Assert.Equal(Score("resume", composed), Score("resume", decomposed));
        Assert.Equal([0, 1, 2, 3, 4, 5], FuzzyMatch.Word("resume", composed)!.Indices);
    }

    [Fact]
    public void RanksAPrefixThenWordStartsThenScatteredLetters()
    {
        Assert.True(Score("doc", "Documents") > Score("doc", "Old Docs"));
        Assert.True(Score("doc", "Old Docs") > Score("doc", "Abdominal cost"));
        Assert.True(Score("nf", "New Folder") > Score("nf", "Info Panel"));
        Assert.True(Score("fol", "Folder") > Score("fol", "Fxoxlxder"));
    }

    [Fact]
    public void HighlightsTheLettersThatEarnedTheScore()
    {
        Assert.Equal("NF", Marked("nf", "New Folder"));
        Assert.Equal("Sp", Marked("sp", "Split right"));
        Assert.Equal("Hid", Marked("hid", "Show Hidden Files"));
    }

    [Fact]
    public void EveryWordOfAQueryMustMatchInAnyOrder()
    {
        Assert.NotNull(FuzzyMatch.Match("new fol", "New Folder"));
        Assert.NotNull(FuzzyMatch.Match("fol new", "New Folder"));
        Assert.Null(FuzzyMatch.Match("new xyz", "New Folder"));
        Assert.Equal("NewFol", Marked("new fol", "New Folder"));
        var empty = FuzzyMatch.Match("  ", "anything")!;
        Assert.Equal(0, empty.Score);
        Assert.Empty(empty.Indices);
    }

    [Fact]
    public void MarkedLettersBecomeRangesOfTheOriginalText()
    {
        var decomposed = "Résumé".Normalize(NormalizationForm.FormD); // é is two UTF-16 units
        var ranges = FuzzyMatch.Ranges(decomposed, [1, 2]);
        Assert.Single(ranges);
        Assert.Equal("é" .Normalize(NormalizationForm.FormD) + "s", decomposed.Substring(ranges[0].Start, ranges[0].Length));
        Assert.Equal(2, FuzzyMatch.Ranges("New Folder", [0, 4]).Count);
    }
}

public class PaletteSectionTests
{
    private static readonly PaletteCommand[] Commands =
    [
        new("tab.new", "New tab", "File", "Ctrl+T"),
        new("file.new-folder", "New folder", "File", "Ctrl+Shift+N"),
        new("go.documents", "Documents", "Go", "Ctrl+Alt+O"),
        new("view.as-icons", "Icons", "View"),
        new("preview.toggle", "Show preview", "View", "Ctrl+Shift+P"),
    ];

    private static readonly PaletteFolder[] Folders =
    [
        new(@"C:\u\Documents", "Documents", @"C:\u\Documents", true),
        new(@"C:\u\Downloads", "Downloads", @"C:\u\Downloads", true),
        new(@"C:\u\Projects\hap", "hap", @"C:\u\Projects\hap", false),
    ];

    private static readonly PaletteTab[] Tabs =
    [
        new("t1", "Documents", @"C:\p\Documents", true),
        new("t2", "hap", @"C:\p\hap", false),
    ];

    private static IReadOnlyList<PaletteSection> Sections(
        string query, IReadOnlyList<PaletteCommand>? commands = null, IReadOnlyList<PaletteFolder>? folders = null,
        IReadOnlyList<PaletteTab>? tabs = null, string[]? recentCommands = null, string[]? recentFolders = null) =>
        PaletteModel.Sections(new PaletteModel.Input(query, commands ?? Commands, folders ?? Folders, tabs ?? Tabs,
            recentCommands ?? [], recentFolders ?? [], @"C:\u\Documents"));

    private static List<string> Ids(IReadOnlyList<PaletteSection> sections, PaletteSectionKind kind) =>
        sections.FirstOrDefault(s => s.Kind == kind)?.Rows.Select(r => r.Id).ToList() ?? [];

    [Fact]
    public void CommandsThenFoldersThenTabs()
    {
        var found = Sections("doc");
        Assert.Equal([PaletteSectionKind.Commands, PaletteSectionKind.Folders, PaletteSectionKind.Tabs], found.Select(s => s.Kind));
        Assert.Equal(["go.documents"], Ids(found, PaletteSectionKind.Commands));
        Assert.Equal([@"C:\u\Documents"], Ids(found, PaletteSectionKind.Folders));
        Assert.Equal(["t1"], Ids(found, PaletteSectionKind.Tabs));
        Assert.Equal([PaletteRowKind.Command, PaletteRowKind.Folder, PaletteRowKind.Tab], PaletteModel.Rows(found).Select(r => r.Kind));
    }

    [Fact]
    public void ASectionWithoutAMatchIsLeftOut() =>
        Assert.Equal([PaletteSectionKind.Commands], Sections("icons").Select(s => s.Kind));

    [Fact]
    public void RowsCarryTheMatchedLettersAndTheShortcut()
    {
        var row = Sections("nf")[0].Rows[0];
        Assert.Equal("file.new-folder", row.Id);
        Assert.Equal([0, 4], row.TitleMarks);
        Assert.Equal("Ctrl+Shift+N", row.Shortcut);
    }

    [Fact]
    public void AWordMayNameTheMenuOrThePathButOnlyFromTheStartOfAWord()
    {
        var found = Sections("go docum");
        Assert.Equal(["go.documents"], Ids(found, PaletteSectionKind.Commands));
        Assert.Equal([0, 1], found[0].Rows[0].HintMarks);
        Assert.Equal([@"C:\u\Projects\hap"], Ids(Sections("projects"), PaletteSectionKind.Folders));
        PaletteCommand[] zoom = [new("w.zoom", "Zoom", "Window")];
        Assert.Empty(Sections("do", zoom, [], []));
        Assert.Equal(["w.zoom"], Ids(Sections("wind", zoom, [], []), PaletteSectionKind.Commands));
        Assert.Empty(Ids(Sections("rojec"), PaletteSectionKind.Folders));
        Assert.Equal([@"C:\u\Projects\hap"], Ids(Sections("proj"), PaletteSectionKind.Folders));
    }

    [Fact]
    public void NothingTypedShowsTheRecentlyUsed()
    {
        var found = Sections("", recentCommands: ["view.as-icons", "tab.new", "gone.command"],
            recentFolders: [@"C:\u\Documents", @"C:\u\Projects\hap", @"C:\u\Downloads"]);
        Assert.Equal([PaletteSectionKind.RecentCommands, PaletteSectionKind.RecentFolders], found.Select(s => s.Kind));
        Assert.Equal(["view.as-icons", "tab.new"], Ids(found, PaletteSectionKind.RecentCommands));
        Assert.Equal([@"C:\u\Projects\hap", @"C:\u\Downloads"], Ids(found, PaletteSectionKind.RecentFolders)); // the folder you are in is left out
        Assert.Empty(Sections(""));
    }

    [Fact]
    public void TheRecentlyUsedGetALiftButNeverBeatAClearlyBetterMatch()
    {
        PaletteCommand[] two = [new("a.file", "New file", "File"), new("b.folder", "New folder", "File")];
        Assert.Equal(["a.file", "b.folder"], Ids(Sections("new f", two), PaletteSectionKind.Commands));
        Assert.Equal(["b.folder", "a.file"], Ids(Sections("new f", two, recentCommands: ["b.folder"]), PaletteSectionKind.Commands));
        PaletteCommand[] other = [new("x.rename", "Rename", "File"), new("x.tab", "New tab", "File")];
        Assert.Equal("x.tab", Ids(Sections("new", other, recentCommands: ["x.rename"]), PaletteSectionKind.Commands)[0]);
    }

    [Fact]
    public void TagsSayWhatARowIs()
    {
        var found = Sections("h", folders:
        [
            new PaletteFolder(@"C:\u\Home", "Home", @"C:\u\Home", true),
            new PaletteFolder(@"C:\u\hap", "hap", @"C:\u\hap", false),
        ]);
        Assert.Equal([PaletteTag.Favorite, PaletteTag.Recent], found.First(s => s.Kind == PaletteSectionKind.Folders).Rows.Select(r => r.Tag).Order());
        Assert.Equal(PaletteTag.Current, Sections("documents").First(s => s.Kind == PaletteSectionKind.Tabs).Rows[0].Tag);
    }

    [Fact]
    public void LongSectionsAreCappedAndStayFast()
    {
        var many = Enumerable.Range(0, 300).Select(i => new PaletteCommand($"c.{i}", $"Some Command Number {i}", "File")).ToList();
        var folders = Enumerable.Range(0, 500)
            .Select(i => new PaletteFolder($@"C:\u\Projects\client-{i}\design", $"design {i}", $@"C:\u\Projects\client-{i}\design", false)).ToList();
        Assert.Equal(PaletteModel.Limit.Commands, Sections("com", many)[0].Rows.Count);
        var clock = Stopwatch.StartNew();
        foreach (var query in new[] { "d", "de", "des", "desi", "sc num" }) Sections(query, many, folders);
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(2), clock.Elapsed.ToString());
    }

    [Fact]
    public void FoldersAreFavoritesThenRecentsEachOnce()
    {
        var list = PaletteModel.Folders(
            [(@"C:\Users\me\Documents", "Papers"), (@"C:\Users\me\Projects", "Projects")],
            [@"C:\Users\me\Downloads", @"C:\Users\me\Documents\", @"C:\"], @"C:\Users\me");
        Assert.Equal(["Papers", "Projects", "Downloads", @"C:\"], list.Select(f => f.Name));
        Assert.Equal([true, true, false, false], list.Select(f => f.IsFavorite));
        Assert.Equal([@"~\Documents", @"~\Projects", @"~\Downloads", @"C:\"], list.Select(f => f.Display));
        Assert.Equal("~", PaletteModel.DisplayPath(@"C:\Users\me", @"C:\Users\me"));
        Assert.Equal(@"C:\Users\meow", PaletteModel.DisplayPath(@"C:\Users\meow", @"C:\Users\me"));
    }
}

public class PaletteRecentsTests
{
    [Fact]
    public void WhatWasUsedGoesToTheFrontOnce()
    {
        var recents = new PaletteRecents(commands: ["b", "a"]);
        recents.Note("a");
        Assert.Equal(["a", "b"], recents.Commands);
        for (var i = 0; i < 30; i++) recents.NoteFolder($@"C:\f{i}");
        Assert.Equal(PaletteRecents.FolderLimit, recents.Folders.Count);
        Assert.Equal(@"C:\f29", recents.Folders[0]);
    }

    [Fact]
    public void OneFolderWrittenTwoWaysIsOneAndTheRecycleBinIsNotAPlace()
    {
        var recents = new PaletteRecents(folders: [@"C:\a\b", @"C:\c"]);
        recents.NoteFolder(@"C:\a\b\");
        Assert.Equal([@"C:\a\b\", @"C:\c"], recents.Folders);
        recents.NoteFolder(@"C:\$Recycle.Bin\S-1-5\old");
        Assert.Equal([@"C:\a\b\", @"C:\c"], recents.Folders);
    }

    [Fact]
    public void ADamagedFileLosesNothingElse()
    {
        var recents = PaletteRecents.FromJson("""{"commands": 3, "folders": ["C:\\x", "relative", "C:\\x\\", "C:\\y"]}""");
        Assert.Empty(recents.Commands);
        Assert.Equal([@"C:\x", @"C:\y"], recents.Folders);
        Assert.Empty(PaletteRecents.FromJson("not json").Folders);
        var round = PaletteRecents.FromJson(new PaletteRecents(["a"], [@"C:\q"]).ToJson());
        Assert.Equal(["a"], round.Commands);
        Assert.Equal([@"C:\q"], round.Folders);
    }

    [Fact]
    public void FoldersFollowRenamesAndGoneOnesAreForgotten()
    {
        var recents = new PaletteRecents(folders: [@"C:\a\old\sub", @"C:\b", @"C:\a\new"]);
        Assert.True(recents.Follow([new PathMove(@"C:\a\old", @"C:\a\new")]));
        Assert.Equal([@"C:\a\new\sub", @"C:\b", @"C:\a\new"], recents.Folders);
        Assert.True(recents.Forget([@"C:\b\"]));
        Assert.Equal([@"C:\a\new\sub", @"C:\a\new"], recents.Folders);
        Assert.True(recents.Forget([@"C:\a\new"])); // what is inside goes with it
        Assert.Empty(recents.Folders);
    }
}
