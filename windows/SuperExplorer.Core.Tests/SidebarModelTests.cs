using System.Globalization;

namespace SuperExplorer.Core.Tests;

public class PinnedFoldersTests
{
    private static PinnedFolders Of(params string[] paths) => PinnedFolders.Empty.Add(paths);
    private static string[] Paths(PinnedFolders folders) => folders.Items.Select(i => i.Path).ToArray();

    [Fact]
    public void AddsAtASlotAndSkipsWhatIsPinned()
    {
        var folders = Of(@"C:\a", @"C:\b").Add([@"c:\A\", @"C:\c", @"C:\c", "relative"], 1);
        Assert.Equal([@"C:\a", @"C:\c", @"C:\b"], Paths(folders));
    }

    [Fact]
    public void OneFolderSpelledTwoWaysIsOne()
    {
        // composed and decomposed é, and another case
        Assert.Single(Of("C:\\Caf\u00e9", "C:\\cafe\u0301").Items);
    }

    [Theory]
    [InlineData(@"C:\a", 3, new[] { @"C:\b", @"C:\c", @"C:\a" })]
    [InlineData(@"C:\c", 0, new[] { @"C:\c", @"C:\a", @"C:\b" })]
    [InlineData(@"C:\a", 2, new[] { @"C:\b", @"C:\a", @"C:\c" })]
    [InlineData(@"C:\a", 1, new[] { @"C:\a", @"C:\b", @"C:\c" })]
    [InlineData(@"C:\a", 0, new[] { @"C:\a", @"C:\b", @"C:\c" })]
    public void MovesBeforeTheSlot(string path, int slot, string[] expected) =>
        Assert.Equal(expected, Paths(Of(@"C:\a", @"C:\b", @"C:\c").Move(path, slot)));

    [Fact]
    public void Removes()
    {
        Assert.Equal([@"C:\b"], Paths(Of(@"C:\a", @"C:\b").Remove(@"c:\a")));
    }

    [Fact]
    public void FirstRunTakesTheQuickAccessPinsElseTheKnownFolders()
    {
        var defaults = FavoriteSpec.Defaults(@"C:\Users\me");
        Assert.Equal([@"C:\Users\me", @"D:\work"], Paths(PinnedFolders.FirstRun(@"C:\Users\me", [@"D:\work", @"C:\Users\me"], defaults)));
        Assert.Equal(defaults.Select(d => d.Path), Paths(PinnedFolders.FirstRun(@"C:\Users\me", [], defaults)));
    }

    [Fact]
    public void FollowsAMoveMarksTheMissingAndMergesTwoPinsOfOneFolder()
    {
        var folders = Of(@"C:\a", @"C:\b", @"C:\gone", @"C:\c");
        var (next, missing, changed) = folders.Applying(new Dictionary<string, PinResolution>
        {
            [PinnedFolders.Key(@"C:\a")] = new(@"C:\moved", "id1"),
            [PinnedFolders.Key(@"C:\b")] = new(@"C:\moved"),
            [PinnedFolders.Key(@"C:\gone")] = PinResolution.Missing,
        });
        Assert.True(changed);
        Assert.Equal([@"C:\moved", @"C:\gone", @"C:\c"], Paths(next));
        Assert.Equal("id1", next.Items[0].Id);
        Assert.Equal([PinnedFolders.Key(@"C:\gone")], missing);
        Assert.False(next.Applying(new Dictionary<string, PinResolution>()).Changed);
    }

    [Fact]
    public void SavesAndReadsBack()
    {
        var folders = new PinnedFolders([new PinnedFolder(@"C:\a", "Mine", "12:ab"), new PinnedFolder(@"C:\b")]);
        var read = PinnedFolders.FromJson(folders.ToJson())!;
        Assert.Equal(folders.Items, read.Items);
        Assert.Equal("Mine", read.Items[0].Title);
        Assert.Equal("b", read.Items[1].Title);
        Assert.Empty(PinnedFolders.FromJson("""{"items":[]}""")!.Items);
        Assert.Null(PinnedFolders.FromJson("{oops"));
        Assert.Null(PinnedFolders.FromJson(null));
        Assert.Single(PinnedFolders.FromJson("""{"items":[null,{"path":"x"},{"path":"C:\\a"},{"path":"c:\\A"}]}""")!.Items);
    }

    [Theory]
    [InlineData(@"C:\$Recycle.Bin\S-1\$R1", true)]
    [InlineData(@"D:\bin\x", true)]
    [InlineData(@"C:\Recycle\x", false)]
    public void KnowsTheRecycleBin(string path, bool expected) => Assert.Equal(expected, PinnedFolders.IsInRecycleBin(path, @"D:\bin"));

    [Fact]
    public void TheIdAnswersBeforeThePath()
    {
        var folders = new HashSet<string> { @"C:\a", @"C:\b" };
        var ids = new Dictionary<string, string> { [@"C:\a"] = "new", [@"C:\b"] = "old" };
        PinResolution Resolve(PinnedFolder pin) => PinResolver.Resolve(
            pin, folders.Contains, p => ids.GetValueOrDefault(p), (id, _) => ids.FirstOrDefault(i => i.Value == id).Key,
            p => p.Contains("Recycle"));

        // renamed to b, and a new folder took the old name
        Assert.Equal(@"C:\b", Resolve(new PinnedFolder(@"C:\a", Id: "old")).Path);
        // the original is gone for good: the folder that has the name now is what is meant
        Assert.Equal(new PinResolution(@"C:\a", "new"), Resolve(new PinnedFolder(@"C:\a", Id: "vanished")));
        Assert.Equal(new PinResolution(@"C:\a", "new"), Resolve(new PinnedFolder(@"C:\a")));
        Assert.Equal(PinResolution.Missing, Resolve(new PinnedFolder(@"C:\none", Id: "vanished")));
        ids[@"C:\$Recycle.Bin\x"] = "recycled";
        folders.Add(@"C:\$Recycle.Bin\x");
        Assert.Equal(PinResolution.Missing, Resolve(new PinnedFolder(@"C:\none", Id: "recycled")));
    }

    [Fact]
    public void TargetsAreTheSelectedFoldersElseTheFolderShown()
    {
        FileEntry Entry(string name, bool folder) => new() { Path = @"C:\x\" + name, Name = name, IsDirectory = folder };
        Assert.Equal([@"C:\x"], PinTargets.Folders([], @"C:\x"));
        Assert.Equal([@"C:\x\a"], PinTargets.Folders([Entry("a", true)], @"C:\x"));
        Assert.Empty(PinTargets.Folders([Entry("a", true), Entry("f", false)], @"C:\x"));
    }
}

public class VolumesTests
{
    private static readonly CultureInfo Invariant = CultureInfo.InvariantCulture;

    [Fact]
    public void SortsByLetterAndFindsTheLongestRoot()
    {
        var volumes = VolumeList.Sorted([
            new VolumeInfo(@"E:\", "Stick (E:)", VolumeKind.Removable), new VolumeInfo(@"C:\", "Disk (C:)", VolumeKind.Fixed)]);
        Assert.Equal([@"C:\", @"E:\"], volumes.Select(v => v.Path));
        Assert.Equal(@"E:\", VolumeList.For(@"e:\photos\2026", volumes)!.Path);
        Assert.Equal(@"E:\", VolumeList.For(@"E:\", volumes)!.Path);
        Assert.Null(VolumeList.For(@"\\server\share\x", volumes));
    }

    [Theory]
    [InlineData(VolumeKind.Removable, true)]
    [InlineData(VolumeKind.Optical, true)]
    [InlineData(VolumeKind.Fixed, false)]
    [InlineData(VolumeKind.Network, false)]
    public void OnlyRemovableAndOpticalDrivesEject(VolumeKind kind, bool expected) =>
        Assert.Equal(expected, new VolumeInfo(@"E:\", "x", kind).CanEject);

    [Theory]
    [InlineData(500L, "500 bytes")]
    [InlineData(1536L, "1.5 KB")]
    [InlineData(10_000_000_000L, "9.31 GB")]
    [InlineData(48_535_000_000L, "45.2 GB")]
    [InlineData(195_421_011_968L, "182 GB")]
    [InlineData(1_099_000_000_000L, "0.99 TB")]
    [InlineData(2_000_398_934_016L, "1.81 TB")]
    public void CapacityInExplorersUnits(long bytes, string expected) => Assert.Equal(expected, DiskUsage.Size(bytes, Invariant));

    [Fact]
    public void TheDiskCardsLineAndBar()
    {
        const long gb = 1L << 30;
        Assert.Equal("182 GB free of 476 GB", DiskUsage.Caption(182 * gb, 476 * gb, Invariant));
        Assert.Null(DiskUsage.Caption(0, 0));
        Assert.Equal(0.75, DiskUsage.UsedShare(1, 4));
        Assert.Equal(0, DiskUsage.UsedShare(1, 0));
    }

    [Fact]
    public void RemembersCollapsedSections()
    {
        var settings = new SidebarSettings();
        Assert.True(settings.Set("drives", true));
        Assert.False(settings.Set("drives", true));
        var read = SidebarSettings.FromJson(settings.ToJson());
        Assert.True(read.IsCollapsed("drives"));
        Assert.False(read.IsCollapsed("favorites"));
        Assert.Empty(SidebarSettings.FromJson("nonsense").Collapsed);
    }
}
