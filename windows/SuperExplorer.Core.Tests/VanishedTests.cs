using SuperExplorer.Core;

namespace SuperExplorer.Core.Tests;

public class FolderErrorWordsTests
{
    [Theory]
    [InlineData(5, FolderErrorKind.Denied)]
    [InlineData(1920, FolderErrorKind.Denied)]
    [InlineData(1326, FolderErrorKind.Denied)]
    [InlineData(2, FolderErrorKind.Gone)]
    [InlineData(3, FolderErrorKind.Gone)]
    [InlineData(161, FolderErrorKind.Gone)]
    [InlineData(267, FolderErrorKind.NotAFolder)]
    [InlineData(21, FolderErrorKind.NotReady)]
    [InlineData(1112, FolderErrorKind.NotReady)]
    [InlineData(1167, FolderErrorKind.NotReady)]
    [InlineData(53, FolderErrorKind.Unreachable)]
    [InlineData(64, FolderErrorKind.Unreachable)]
    [InlineData(67, FolderErrorKind.Unreachable)]
    [InlineData(1231, FolderErrorKind.Unreachable)]
    [InlineData(1232, FolderErrorKind.Unreachable)]
    [InlineData(1201, FolderErrorKind.Unreachable)]
    [InlineData(32, FolderErrorKind.Other)]
    [InlineData(1392, FolderErrorKind.Other)]
    public void EveryCodeFallsInTheKindWithItsSentence(int code, FolderErrorKind kind)
    {
        var error = FolderError.Describe(@"C:\x\Name", code);
        Assert.Equal(kind, error.Kind);
        Assert.Contains("Name", error.Message);
    }

    [Fact]
    public void AnEmptyCardReaderSaysThereIsNoDisk()
    {
        Assert.Equal("There’s no disk in “E:\\”. Insert a card or disk and try again.", FolderError.Describe(@"E:\", 1112).Message);
    }

    [Fact]
    public void OnlyADeniedFolderOffersRetryAsAdministrator()
    {
        foreach (var code in new[] { 2, 3, 21, 53, 267, 32, 1392, 1112 }) Assert.False(FolderError.Describe(@"C:\x", code).CanRetryAsAdministrator);
        Assert.True(FolderError.Describe(@"C:\x", 5).CanRetryAsAdministrator);
    }
}

public class VanishedFolderTests
{
    /// <summary>A disk as a table: folders with their ids; a path under a drive that is not listed does not exist.</summary>
    private sealed class Disk : IFileProbe
    {
        public readonly Dictionary<string, FileIdentity> Folders = new(PathUtil.Comparer);
        public readonly HashSet<string> Links = new(PathUtil.Comparer);
        private uint next = 1;

        public Disk(params string[] folders)
        {
            foreach (var f in folders) Add(f);
        }

        public FileIdentity Add(string path)
        {
            var id = new FileIdentity(7, "id" + next++);
            Folders[PathUtil.Normalize(path)] = id;
            return id;
        }

        public void Rename(string from, string to)
        {
            var id = Folders[PathUtil.Normalize(from)];
            Folders.Remove(PathUtil.Normalize(from));
            Folders[PathUtil.Normalize(to)] = id;
        }

        public bool IsFolder(string path) => Folders.ContainsKey(PathUtil.Normalize(path));
        public IEnumerable<string> Subfolders(string path) => Folders.Keys.Where(k => PathUtil.Same(PathUtil.Parent(k), path) && !PathUtil.Same(k, path));
        public FileFacts? Look(string path, bool followLink) =>
            Folders.TryGetValue(PathUtil.Normalize(path), out var id) ? new FileFacts(id, true, Links.Contains(PathUtil.Normalize(path))) : null;
        public string RealPath(string path) => path;
    }

    private static VanishedResolution Resolve(Disk disk, string path, FileIdentity? identity, params string[] mounts) =>
        VanishedFolder.Resolve(path, identity, @"C:\Users\me", mounts, disk.IsFolder, disk.Subfolders, disk);

    [Fact]
    public void ADeletedFolderGoesToTheNearestParentThatExists()
    {
        var disk = new Disk(@"C:\", @"C:\Users\me", @"C:\Work", @"C:\Work\a");
        var id = disk.Folders[@"C:\Work\a"];
        disk.Folders.Remove(@"C:\Work\a");
        disk.Folders.Remove(@"C:\Work");
        var resolution = Resolve(disk, @"C:\Work\a\deep", id);
        Assert.Equal(@"C:\", resolution.Ancestor);
        Assert.Null(resolution.Moved);
        Assert.Equal(@"C:\", resolution.Target);
    }

    [Fact]
    public void ARenamedFolderIsFoundByItsFileId()
    {
        var disk = new Disk(@"C:\", @"C:\Users\me", @"C:\Work", @"C:\Work\a", @"C:\Work\other");
        var id = disk.Folders[@"C:\Work\a"];
        disk.Rename(@"C:\Work\a", @"C:\Work\renamed");
        var resolution = Resolve(disk, @"C:\Work\a", id);
        Assert.Equal(@"C:\Work", resolution.Ancestor);
        Assert.Equal(@"C:\Work\renamed", resolution.Moved);
        Assert.Equal(@"C:\Work\renamed", resolution.Target);
    }

    [Fact]
    public void AFolderWithNoKnownIdentityIsNeverMistakenForAnother()
    {
        var disk = new Disk(@"C:\", @"C:\Work", @"C:\Work\b");
        Assert.Null(Resolve(disk, @"C:\Work\a", null).Moved);
        // a drive without lasting ids names a folder by its path: a rename cannot be told from a delete
        Assert.Null(Resolve(disk, @"C:\Work\a", new FileIdentity(7, @"path:c:\work\a")).Moved);
    }

    [Fact]
    public void ALinkToTheFolderIsNotTheFolder()
    {
        var disk = new Disk(@"C:\", @"C:\Work", @"C:\Work\a");
        var id = disk.Folders[@"C:\Work\a"];
        disk.Folders.Remove(@"C:\Work\a");
        disk.Folders[@"C:\Work\link"] = id;
        disk.Links.Add(@"C:\Work\link");
        Assert.Null(Resolve(disk, @"C:\Work\a", id).Moved);
    }

    [Fact]
    public void ALostDriveGoesHome()
    {
        var disk = new Disk(@"C:\", @"C:\Users\me");
        var resolution = Resolve(disk, @"E:\Photos\2026", new FileIdentity(9, "x"));
        Assert.Equal(@"C:\Users\me", resolution.Target);
    }

    [Fact]
    public void WhenOnlyWhereDrivesAreMountedIsLeftThePaneGoesHome()
    {
        var disk = new Disk(@"C:\", @"C:\Users\me", @"C:\Drives");
        Assert.Equal(@"C:\Users\me", Resolve(disk, @"C:\Drives\Card\DCIM", null, @"C:\Drives").Target);
        // …but an ordinary folder's parent being the drive's root is just the parent
        Assert.Equal(@"C:\", Resolve(disk, @"C:\gone", null, @"C:\Drives").Target);
    }

    [Fact]
    public void TheSentenceNamesWhatWentOrWhereItWent()
    {
        Assert.Equal("“api-server” was moved or deleted", VanishedFolder.Message(@"C:\Work\api-server", null));
        Assert.Equal("Followed “a” to “b”", VanishedFolder.Message(@"C:\Work\a", @"C:\Work\b"));
    }

    [Fact]
    public void ADeepPaneSaysTheNameOfTheFolderThatWent()
    {
        Assert.Equal(@"C:\Work\api", VanishedFolder.GoneFolder(@"C:\Work\api\src\deep", @"C:\Work"));
        Assert.Equal(@"C:\Work\api", VanishedFolder.GoneFolder(@"C:\Work\api", @"C:\Work"));
        Assert.Equal(@"E:\Photos", VanishedFolder.GoneFolder(@"E:\Photos", @"C:\Users\me")); // not below it: its own
    }

    [Fact]
    public void ABackFolderIsReadAgainOnceAndThenOnlyWhenItsTurnComes()
    {
        var gate = new ReviveGate(10_000);
        var t = new DateTime(2026, 1, 1, 12, 0, 0);
        Assert.Null(gate.Ask(@"C:\Work", t));
        Assert.Equal(7000, gate.Ask(@"c:\work", t.AddSeconds(3)));      // looked at again in 7 s, never dropped
        Assert.Null(gate.Ask(@"C:\Work", t.AddSeconds(10)));              // its turn
        Assert.Null(gate.Ask(@"C:\Other", t.AddSeconds(10)));             // another folder has its own turn
    }

    [Fact]
    public void TheSettleIs600MillisecondsAndATestMayChangeIt()
    {
        Assert.Equal(600, AppEnvironment.From(new Dictionary<string, string>(), @"C:\Users\me", @"C:\Users\me\AppData").VanishedSettleMilliseconds);
        var vars = new Dictionary<string, string> { ["SE_E2E"] = "1", ["SE_VANISHED_SETTLE_MS"] = "30000" };
        Assert.Equal(30000, AppEnvironment.From(vars, @"C:\Users\me", @"C:\Users\me\AppData").VanishedSettleMilliseconds);
        vars.Remove("SE_E2E"); // ignored outside a test
        Assert.Equal(600, AppEnvironment.From(vars, @"C:\Users\me", @"C:\Users\me\AppData").VanishedSettleMilliseconds);
    }
}

public class FollowMovesTests
{
    private static PaneState Pane(string path, params string[] selected)
    {
        var pane = new PaneState(path);
        pane.SetSelection(selected);
        return pane;
    }

    [Fact]
    public void ARenameMovesPathHistoryAndSelection()
    {
        var pane = new PaneState(@"C:\Work");
        pane.Navigate(@"C:\Work\a");
        pane.Navigate(@"C:\Work\a\src", select: [@"C:\Work\a\src\x.txt"]);
        Assert.True(pane.FollowMove(@"C:\Work\a", @"C:\Work\b"));
        Assert.Equal(@"C:\Work\b\src", pane.Path);
        Assert.Equal([@"C:\Work", @"C:\Work\b", @"C:\Work\b\src"], pane.History);
        Assert.Equal([@"C:\Work\b\src\x.txt"], pane.Selection);
        Assert.True(pane.GoBack());
        Assert.Equal(@"C:\Work\b", pane.Path);
    }

    [Fact]
    public void ANeighbourWhoseNameStartsTheSameIsLeftAlone()
    {
        var pane = Pane(@"C:\Work\abc");
        Assert.False(pane.FollowMove(@"C:\Work\ab", @"C:\Work\x"));
        Assert.Equal(@"C:\Work\abc", pane.Path);
    }

    [Fact]
    public void ADeletedFolderTakesThePaneToTheOneAboveAndTheDeadPlacesLeaveTheHistory()
    {
        var pane = new PaneState(@"C:\Work");
        pane.Navigate(@"C:\Work\a");
        pane.Navigate(@"C:\Work\a\deep");
        pane.Navigate(@"C:\Other");
        pane.Navigate(@"C:\Work\a");
        Assert.True(pane.FollowGone(@"C:\Work\a"));
        Assert.Equal(@"C:\Work", pane.Path);
        // Work, Other, Work: the dead entries are gone and the two entries that became one folder beside each other are one
        Assert.Equal([@"C:\Work", @"C:\Other", @"C:\Work"], pane.History);
        Assert.Equal(2, pane.HistoryIndex);
    }

    [Fact]
    public void APaneOutsideTheDeadFolderIsUntouched()
    {
        var pane = Pane(@"C:\Elsewhere");
        Assert.False(pane.FollowGone(@"C:\Work\a"));
        Assert.Equal(@"C:\Elsewhere", pane.Path);
    }
}

public class ElevatedLaunchTests
{
    [Fact]
    public void TheArgumentsRoundTripAndAnythingElseIsNotAnElevatedLaunch()
    {
        Assert.Equal(@"C:\Secret", ElevatedLaunch.TryParse([ElevatedLaunch.Argument, @"C:\Secret"]));
        Assert.Null(ElevatedLaunch.TryParse([@"C:\Secret"]));
        Assert.Null(ElevatedLaunch.TryParse([ElevatedLaunch.Argument]));
    }

    [Fact]
    public void TheElevatedCopyKeepsItsOwnUserData()
    {
        var env = AppEnvironment.From(new Dictionary<string, string> { ["SE_USER_DATA"] = @"C:\Data" }, @"C:\Users\me", @"C:\L");
        var elevated = ElevatedLaunch.For(env, @"C:\Secret");
        Assert.Equal(@"C:\Data\elevated", elevated.UserData);
        Assert.Equal(@"C:\Secret", elevated.StartPath);
    }
}
