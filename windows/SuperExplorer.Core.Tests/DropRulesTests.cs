namespace SuperExplorer.Core.Tests;

public class DropRulesTests
{
    /// <summary>A disk in a table: path → (volume, id, folder?). A link is a path that points at another one.</summary>
    private sealed class FakeDisk : IFileProbe
    {
        private readonly Dictionary<string, (uint Volume, string Id, bool Dir)> things = new(PathUtil.Comparer);
        private readonly Dictionary<string, string> links = new(PathUtil.Comparer);

        public FakeDisk Dir(string path, uint volume = 1, string? id = null) { things[path] = (volume, id ?? path, true); return this; }
        public FakeDisk File(string path, uint volume = 1) { things[path] = (volume, path, false); return this; }
        public FakeDisk Link(string path, string to) { links[path] = to; things[path] = (things[to].Volume, "link:" + path, things[to].Dir); return this; }

        public FileFacts? Look(string path, bool followLink)
        {
            path = PathUtil.Normalize(path);
            if (followLink && links.TryGetValue(path, out var to)) path = to;
            if (!things.TryGetValue(path, out var t)) return null;
            return new FileFacts(new FileIdentity(t.Volume, t.Id.ToLowerInvariant()), t.Dir, links.ContainsKey(path));
        }

        public string RealPath(string path)
        {
            path = PathUtil.Normalize(path);
            foreach (var (link, to) in links)
                if (PathUtil.Same(path, link)) return to;
                else if (PathUtil.IsInside(path, link)) return PathUtil.Combine(to, path[(link.Length + 1)..]);
            return path;
        }
    }

    private static FakeDisk Disk() => new FakeDisk()
        .Dir(@"C:\").Dir(@"D:\", 2).Dir(@"C:\a").Dir(@"C:\a\sub").File(@"C:\a\x.txt").File(@"C:\a\y.txt").Dir(@"C:\b")
        .Dir(@"C:\b\deep").File(@"D:\o.txt", 2).Dir(@"D:\e", 2);

    private static DropDecision Decide(FakeDisk disk, string[] sources, string target, DropKeys? keys = null,
        DropEffects offered = DropEffects.All) =>
        DropRules.Decide(new DropRules.SourceFacts(sources, disk), target, offered, keys ?? DropKeys.None, disk);

    private static DropMode? Mode(DropDecision d) => (d as DropDecision.Accepted)?.Choice.Mode;

    [Fact]
    public void WithinADriveMovesAndFromAnotherDriveCopies()
    {
        var disk = Disk();
        Assert.Equal(DropMode.Move, Mode(Decide(disk, [@"C:\a\x.txt"], @"C:\b")));
        Assert.Equal(DropMode.Copy, Mode(Decide(disk, [@"D:\o.txt"], @"C:\b")));
        Assert.Equal(DropMode.Copy, Mode(Decide(disk, [@"C:\a\x.txt", @"D:\o.txt"], @"C:\b")));
    }

    [Fact]
    public void CtrlCopiesShiftMovesAltMakesAShortcut()
    {
        var disk = Disk();
        Assert.Equal(DropMode.Copy, Mode(Decide(disk, [@"C:\a\x.txt"], @"C:\b", new DropKeys(true, false, false))));
        Assert.Equal(DropMode.Move, Mode(Decide(disk, [@"D:\o.txt"], @"C:\b", new DropKeys(false, true, false))));
        Assert.Equal(DropMode.Link, Mode(Decide(disk, [@"C:\a\x.txt"], @"C:\b", new DropKeys(false, false, true))));
        Assert.Equal(DropMode.Link, Mode(Decide(disk, [@"C:\a\x.txt"], @"C:\b", new DropKeys(true, true, false))));
    }

    [Fact]
    public void AKeyTheSourceDoesNotAllowIsNoDrop_AndADefaultGivesWay()
    {
        var disk = Disk();
        Assert.Equal(new DropDecision.Refused(DropRefusal.Unsupported),
            Decide(disk, [@"C:\a\x.txt"], @"C:\b", new DropKeys(false, true, false), DropEffects.Copy));
        Assert.Equal(new DropDecision.Refused(DropRefusal.Unsupported),
            Decide(disk, [@"C:\a\x.txt"], @"C:\b", new DropKeys(false, false, true), DropEffects.Copy | DropEffects.Move));
        Assert.Equal(DropMode.Copy, Mode(Decide(disk, [@"C:\a\x.txt"], @"C:\b", offered: DropEffects.Copy)));
        Assert.Equal(DropMode.Move, Mode(Decide(disk, [@"D:\o.txt"], @"C:\b", offered: DropEffects.Move)));
        Assert.Equal(new DropDecision.Refused(DropRefusal.Unsupported), Decide(disk, [@"C:\a\x.txt"], @"C:\b", offered: DropEffects.Link));
    }

    [Fact]
    public void AFolderNeverGoesIntoItselfOrItsOwnSubfolder()
    {
        var disk = Disk();
        Assert.Equal(new DropDecision.Refused(DropRefusal.IntoItself), Decide(disk, [@"C:\a"], @"C:\a"));
        Assert.Equal(new DropDecision.Refused(DropRefusal.IntoItself), Decide(disk, [@"C:\a"], @"C:\a\sub"));
        // also with Ctrl: a copy of a folder into itself would never end
        Assert.Equal(new DropDecision.Refused(DropRefusal.IntoItself), Decide(disk, [@"C:\a"], @"C:\a\sub", new DropKeys(true, false, false)));
        Assert.True(Decide(disk, [@"C:\a\sub"], @"C:\b").IsAccepted);
        Assert.True(Decide(disk, [@"C:\b"], @"C:\a").IsAccepted);
    }

    [Fact]
    public void ARefusalHoldsWhateverTheSpellingOfThePath()
    {
        var disk = Disk().Link(@"C:\shortcut", @"C:\a\sub");
        Assert.Equal(new DropDecision.Refused(DropRefusal.IntoItself), Decide(disk, [@"c:\A"], @"C:\shortcut"));
        // a drop on a folder reached by a link that lies elsewhere
        Assert.Equal(new DropDecision.Refused(DropRefusal.IntoItself), Decide(disk, [@"C:\a"], @"C:\shortcut\"));
    }

    [Fact]
    public void WhatIsAlreadyInTheFolderIsLeftAlone()
    {
        var disk = Disk();
        Assert.Equal(new DropDecision.Refused(DropRefusal.AlreadyThere), Decide(disk, [@"C:\a\x.txt"], @"C:\a"));
        var mixed = Assert.IsType<DropDecision.Accepted>(Decide(disk, [@"C:\a\x.txt", @"C:\b\deep"], @"C:\a"));
        Assert.Equal([@"C:\b\deep"], mixed.Items);
        // Ctrl copies into the folder the items are in: a duplicate, not nothing, but the same folder is still "already there" here
        Assert.Equal(new DropDecision.Refused(DropRefusal.AlreadyThere), Decide(disk, [@"C:\a\x.txt"], @"C:\A"));
    }

    [Fact]
    public void ATargetThatIsNoFolderIsRefused()
    {
        var disk = Disk();
        Assert.Equal(new DropDecision.Refused(DropRefusal.NotAFolder), Decide(disk, [@"C:\a\x.txt"], @"C:\a\y.txt"));
        Assert.Equal(new DropDecision.Refused(DropRefusal.NotAFolder), Decide(disk, [@"C:\a\x.txt"], @"C:\gone"));
        Assert.Equal(new DropDecision.Refused(DropRefusal.NothingDragged), Decide(disk, [], @"C:\b"));
        Assert.Equal(new DropDecision.Refused(DropRefusal.NothingDragged), Decide(disk, [@"C:\gone.txt"], @"C:\b"));
    }

    [Fact]
    public void RepeatsAndItemsInsideADraggedFolderAreNotSeparateThings()
    {
        var disk = Disk();
        var facts = new DropRules.SourceFacts([@"C:\a", @"c:\A\", @"C:\a\x.txt", @"C:\a\sub\..\y.txt", @"D:\o.txt"], disk);
        Assert.Equal([@"C:\a", @"D:\o.txt"], facts.Paths);
        var accepted = Assert.IsType<DropDecision.Accepted>(DropRules.Decide(facts, @"C:\b", DropEffects.All, DropKeys.None, disk));
        Assert.Equal(DropMode.Copy, accepted.Choice.Mode); // one of them is from another drive
    }

    [Fact]
    public void ADriveRootIsNeverDragged()
    {
        var disk = Disk();
        Assert.Equal(new DropDecision.Refused(DropRefusal.NothingDragged), Decide(disk, [@"D:\"], @"C:\b"));
    }

    [Fact]
    public void IdentityIsTheVolumeAndTheFileIdNotTheName()
    {
        // two names for one folder on one volume (a subst, a mount): the ids agree, so the drop is into itself
        var disk = new FakeDisk().Dir(@"C:\").Dir(@"C:\a", 1, "id-a").Dir(@"X:\", 1).Dir(@"X:\mirror", 1, "id-a");
        Assert.Equal(new DropDecision.Refused(DropRefusal.IntoItself), Decide(disk, [@"C:\a"], @"X:\mirror"));
    }

    [Fact]
    public void ADraggedLinkIsTheLinkNotItsTarget()
    {
        var disk = Disk().Link(@"C:\b\jump", @"C:\a");
        // the junction can go into the folder it points at: it is a thing of its own
        Assert.True(Decide(disk, [@"C:\b\jump"], @"C:\a").IsAccepted);
    }
}

public class ShortcutNamesTests
{
    [Fact]
    public void NumbersTheWayExplorerDoes()
    {
        Assert.Equal("a.txt - Shortcut.lnk", ShortcutNames.For("a.txt", 1));
        Assert.Equal("a.txt - Shortcut (3).lnk", ShortcutNames.For("a.txt", 3));
    }
}
