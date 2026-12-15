namespace SuperExplorer.Core.Tests;

public class ContextMenuTests
{
    private static ContextMenuSlot Slot(string id, int group, int order) => new(id, group, order);

    private static FileEntry Entry(string name, bool directory = false, LinkKind link = LinkKind.None) =>
        new() { Path = @"C:\f\" + name, Name = name, IsDirectory = directory, Link = link };

    [Fact]
    public void LinesAreSortedByGroupThenOrderWithSeparatorsBetweenGroups() =>
        Assert.Equal(new[] { "open", "openwith", null, "cut", null, "copyaspath" },
            ContextMenuLayout.Arrange([Slot("copyaspath", 40, 50), Slot("openwith", 1, 2), Slot("cut", 30, 1), Slot("open", 1, 1)]));

    [Fact]
    public void TiesKeepTheOrderTheyWereRegisteredIn() =>
        Assert.Equal(new[] { "b", "a" }, ContextMenuLayout.Arrange([Slot("b", 1, 1), Slot("a", 1, 1)]));

    [Fact]
    public void NothingHasNoSeparator() => Assert.Empty(ContextMenuLayout.Arrange([]));

    [Fact]
    public void OpenWithIsForFilesOnly()
    {
        Assert.True(ContextMenuRules.ShowsOpenWith([Entry("a.txt"), Entry("b.png")]));
        Assert.False(ContextMenuRules.ShowsOpenWith([]));
        Assert.False(ContextMenuRules.ShowsOpenWith([Entry("a.txt"), Entry("folder", directory: true)]));
        Assert.False(ContextMenuRules.ShowsOpenWith([Entry("tool.EXE")]));
        Assert.False(ContextMenuRules.ShowsOpenWith([Entry("short.lnk", link: LinkKind.Shortcut)]));
    }

    [Theory]
    [InlineData(@"C:\a\b.txt", true)]
    [InlineData(@"C:\", true)]
    [InlineData(@"\\server\share\b.txt", true)]
    [InlineData(@"C:\a\b.", false)]
    [InlineData(@"C:\a \b.txt", false)]
    public void ANameTheShellWouldReadAsAnotherGetsNoWindowsLines(string path, bool can) =>
        Assert.Equal(can, ContextMenuRules.ShellCanName([path]));

    [Fact]
    public void AHugeSelectionGetsNoWindowsLines() =>
        Assert.False(ContextMenuRules.ShellCanName(Enumerable.Repeat(@"C:\a", ContextMenuRules.ShellLimit + 1).ToList()));

    [Theory]
    [InlineData("open", false, false, VerbKind.Remove)]
    [InlineData("OpenAs", false, false, VerbKind.Remove)]
    [InlineData("copyaspath", false, false, VerbKind.Remove)]
    [InlineData("Copy", false, false, VerbKind.App)]
    [InlineData("properties", true, false, VerbKind.App)]
    [InlineData("delete", false, false, VerbKind.App)]
    [InlineData("delete", false, true, VerbKind.Remove)]
    [InlineData("rename", false, true, VerbKind.Remove)]
    [InlineData("paste", true, false, VerbKind.Remove)]
    [InlineData("paste", false, false, VerbKind.App)]
    [InlineData("eject", false, true, VerbKind.Remove)]
    [InlineData("eject", false, false, VerbKind.Windows)]
    [InlineData("print", false, false, VerbKind.Windows)]
    [InlineData("", false, false, VerbKind.Windows)]
    public void WhatHappensToAWindowsLine(string verb, bool background, bool sidebar, VerbKind kind) =>
        Assert.Equal(kind, ContextMenuRules.Classify(verb, background, sidebar));

    [Fact]
    public void TheNewMenusLinesAreTold()
    {
        Assert.True(ContextMenuRules.MakesNewItem("NewFolder"));
        Assert.True(ContextMenuRules.MakesNewItem(".txt"));
        Assert.False(ContextMenuRules.MakesNewItem("print"));
        Assert.False(ContextMenuRules.MakesNewItem("delete"));
    }

    [Fact]
    public void CopyAsPathQuotesEachPath() =>
        Assert.Equal("\"C:\\a b\"\r\n\"C:\\c\"", ContextMenuRules.CopyPathText([@"C:\a b", @"C:\c"]));

    private static OpenWithApp App(string name, bool isDefault = false, string? id = null) => new(id ?? name + ".exe", name, isDefault);

    [Fact]
    public void TheDefaultAppComesFirstThenTheRestByName() =>
        Assert.Equal(new[] { "Zed", "Alpha", "Beta" },
            OpenWithApps.Tidy([App("Beta"), App("Zed", isDefault: true), App("Alpha")]).Select(a => a.Name));

    [Fact]
    public void OneLinePerNameAndTheDefaultWins()
    {
        var tidy = OpenWithApps.Tidy([App("Paint", id: "a"), App("paint", isDefault: true, id: "b"), App("  "), App("x", id: "")]);
        var only = Assert.Single(tidy);
        Assert.Equal("b", only.Id);
    }

    [Fact]
    public void TheListIsCut() =>
        Assert.Equal(OpenWithApps.MaxApps, OpenWithApps.Tidy(Enumerable.Range(0, 100).Select(i => App("a" + i))).Count);

    [Fact]
    public void SeveralKindsOfFileOfferOnlyAppsThatOpenThemAll()
    {
        var combined = OpenWithApps.Combine(
        [
            [App("Editor", isDefault: true), App("Viewer", isDefault: false), App("OnlyText")],
            [App("Viewer", isDefault: true), App("Editor")],
        ]);
        Assert.Equal(new[] { "Editor", "Viewer" }, combined.Select(a => a.Name));
        // two different defaults: neither is marked
        Assert.DoesNotContain(combined, a => a.IsDefault);
        Assert.Empty(OpenWithApps.Combine([]));
    }
}
