using SuperExplorer.Core;

namespace SuperExplorer.Shell.Tests;

public class SidebarShellTests
{
    private static PinResolution Resolve(PinnedFolder pin) => PinResolver.Resolve(
        pin, Directory.Exists, FolderIdentity.Of, FolderIdentity.PathOf, p => PinnedFolders.IsInRecycleBin(p));

    [Fact]
    public void APinFollowsItsFolderThroughRenameAndMove()
    {
        using var temp = new TempFolder();
        var path = temp.Folder("Projects");
        var pin = new PinnedFolder(path, Id: FolderIdentity.Of(path));
        Assert.NotNull(pin.Id); // the temp folder is on NTFS

        Directory.Move(path, temp.At("Renamed"));
        Assert.Equal(temp.At("Renamed"), Resolve(pin).Path);

        temp.Folder("Elsewhere");
        Directory.Move(temp.At("Renamed"), temp.At(@"Elsewhere\Moved"));
        Assert.Equal(temp.At(@"Elsewhere\Moved"), Resolve(pin).Path);

        // another folder takes the old name: the pin stays with its own folder
        temp.Folder("Projects");
        Assert.Equal(temp.At(@"Elsewhere\Moved"), Resolve(pin).Path);

        // gone for good, and the old name is free again: missing
        Directory.Delete(temp.At("Projects"));
        Directory.Delete(temp.At(@"Elsewhere\Moved"));
        Assert.Equal(PinResolution.Missing, Resolve(pin));
    }

    [Fact]
    public void NoIdWithoutAFolder()
    {
        using var temp = new TempFolder();
        Assert.Null(FolderIdentity.Of(temp.At("nothing")));
        Assert.Null(FolderIdentity.Of(@"\\server\share\x"));
        Assert.Null(FolderIdentity.PathOf("nonsense", temp.Path));
        Assert.Null(FolderIdentity.PathOf("0:00000000000000000000000000000000", temp.Path));
    }

    [Fact]
    public void ReadsTheRoomOfADrive()
    {
        using var temp = new TempFolder();
        var (free, total) = DiskSpace.Of(temp.Path)!.Value;
        Assert.True(total > 0 && free >= 0 && free <= total);
        Assert.Null(DiskSpace.Of(temp.At("nothing")));
    }

    [Fact]
    public void ReadsNetworkLocationsFromTheirShortcuts()
    {
        using var temp = new TempFolder();
        var target = temp.Folder("Share");
        temp.Folder(@"Links\Team files");
        LinkFixtures.Shortcut(temp.At(@"Links\Team files\target.lnk"), target);
        LinkFixtures.Shortcut(temp.At(@"Links\Archive.lnk"), target);
        temp.Folder(@"Links\Empty");
        var places = SidebarSources.NetworkLocations(temp.At("Links"));
        Assert.Equal(["Archive", "Team files"], places.Select(p => p.Title));
        Assert.All(places, p => Assert.Equal(target, p.Path, ignoreCase: true));
        Assert.Empty(SidebarSources.NetworkLocations(temp.At("nothing")));
    }

    [Fact]
    public void CloudFoldersAreTheOnesThatExist()
    {
        using var temp = new TempFolder();
        var one = temp.Folder("OneDrive");
        var places = SidebarSources.Folders([one, null, "", one + "\\", temp.At("gone")]);
        Assert.Equal([new Place(one, "OneDrive")], places);
    }

    // read-only: lists this PC's drives, changes nothing
    [Fact]
    public void EveryDriveIsNamedWithItsLetter()
    {
        var drives = Drives.List();
        Assert.Equal(DriveInfo.GetDrives().Length, drives.Count);
        Assert.All(drives, d => Assert.Contains($"({d.Path[..2]})", d.Title));
    }
}
