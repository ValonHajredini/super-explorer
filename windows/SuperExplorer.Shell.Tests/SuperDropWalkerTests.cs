using System.Diagnostics;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

internal static class SuperDropDiskHelpers
{
    public static SuperDropPlannedEntry Plan(int index, string path, SuperDropEntryKind kind, long size = 0, SuperDropMacData? mac = null, string? link = null) =>
        new(index, new SuperDropEntry(path, kind, size, link, mac), path);

    public static string Junction(string link, string target)
    {
        var start = new ProcessStartInfo("cmd.exe", $"/c mklink /J \"{link}\" \"{target}\"") { CreateNoWindow = true, UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true };
        using var process = Process.Start(start)!;
        process.WaitForExit();
        Assert.True(process.ExitCode == 0, "mklink /J failed");
        return link;
    }
}

public class SuperDropWalkerTests
{
    [Fact]
    public void TheWalkerListsFoldersBeforeTheirContentsInStableOrderWithStamps()
    {
        using var temp = new TempFolder();
        var top = Path.Combine(temp.Path, "Photos");
        Directory.CreateDirectory(Path.Combine(top, "b-folder"));
        Directory.CreateDirectory(Path.Combine(top, "a-folder"));
        File.WriteAllText(Path.Combine(top, "b-folder", "z.txt"), "zzz");
        File.WriteAllText(Path.Combine(top, "a-folder", "y.txt"), "yy");
        File.WriteAllText(Path.Combine(top, "m.txt"), "m");
        var single = Path.Combine(temp.Path, "single.bin");
        File.WriteAllBytes(single, new byte[5000]);

        var manifest = SuperDropWalker.Walk([top, single]);

        Assert.Equal(["Photos", "Photos/a-folder", "Photos/a-folder/y.txt", "Photos/b-folder", "Photos/b-folder/z.txt", "Photos/m.txt", "single.bin"],
            manifest.Entries.Select(e => e.Entry.Path).ToArray());
        Assert.Equal(4, manifest.FileCount);
        Assert.Equal(3, manifest.FolderCount);
        Assert.Equal(3 + 2 + 1 + 5000, manifest.Size);
        Assert.Equal(5000, manifest.Largest);
        Assert.Equal(["Photos", "single.bin"], manifest.Tops.Select(t => t.WireName).ToArray());
        var file = manifest.Entries.Single(e => e.Entry.Path == "Photos/m.txt");
        Assert.NotNull(file.Stamp);
        Assert.Equal(1, file.Stamp!.Size);
        Assert.Equal(file.Stamp, SuperDropFileStamp.Read(file.DiskPath));
        Assert.Equal(manifest.WireEntries.Select(e => (e.Path, e.Kind, e.Size)), SuperDropWalker.Walk([top, single]).WireEntries.Select(e => (e.Path, e.Kind, e.Size))); // stable
        File.AppendAllText(file.DiskPath, "more");
        Assert.NotEqual(file.Stamp, SuperDropFileStamp.Read(file.DiskPath)); // §13.6: a changed file has another stamp
    }

    [Fact]
    public void JunctionsAreNotFollowedAndAreCounted()
    {
        using var temp = new TempFolder();
        using var outside = new TempFolder();
        File.WriteAllText(Path.Combine(outside.Path, "secret.txt"), "do not send");
        var top = Path.Combine(temp.Path, "Top");
        Directory.CreateDirectory(top);
        File.WriteAllText(Path.Combine(top, "ok.txt"), "ok");
        SuperDropDiskHelpers.Junction(Path.Combine(top, "jump"), outside.Path);
        try
        {
            var manifest = SuperDropWalker.Walk([top]);
            Assert.Equal(["Top", "Top/ok.txt"], manifest.Entries.Select(e => e.Entry.Path).ToArray());
            Assert.Equal(1, manifest.Links);
            Assert.Throws<SuperDropWalkException>(() => SuperDropWalker.Walk([Path.Combine(top, "jump")])); // a junction picked itself is left out
        }
        finally { Directory.Delete(Path.Combine(top, "jump")); } // the junction only, never what it points to
        Assert.True(File.Exists(Path.Combine(outside.Path, "secret.txt")));
    }

    [Fact]
    public void NamesAreAsOnDiskIncludingATrailingDotAndALongPath()
    {
        using var temp = new TempFolder();
        var top = Path.Combine(temp.Path, "Top");
        Directory.CreateDirectory(top);
        File.WriteAllText(PathUtil.Extended(Path.Combine(top, "name.")), "x"); // Win32 would strip the dot: only the \\?\ form can make it
        var deep = top;
        for (var i = 0; i < 5; i++) deep = Path.Combine(deep, new string((char)('a' + i), 60));
        Directory.CreateDirectory(PathUtil.Extended(deep));
        File.WriteAllText(PathUtil.Extended(Path.Combine(deep, "leaf.txt")), "deep");
        Assert.True(Path.Combine(deep, "leaf.txt").Length > 300);

        var manifest = SuperDropWalker.Walk([top]);
        Assert.Contains(manifest.Entries, e => e.Entry.Path == "Top/name.");
        Assert.Contains(manifest.Entries, e => e.Entry.Path.EndsWith("/leaf.txt") && e.Entry.Size == 4);
        Assert.Equal(6, manifest.Entries.Count(e => e.Entry.Kind == SuperDropEntryKind.Folder));
    }

    [Fact]
    public void ControlCharactersInANameBecomeUnderscoreWithTheTrueNameKept()
    {
        using var temp = new TempFolder();
        var top = Path.Combine(temp.Path, "Top");
        Directory.CreateDirectory(top);
        var odd = "Icon\u0085x"; // a C1 control: legal on NTFS, hostile on the wire
        File.WriteAllText(PathUtil.Extended(Path.Combine(top, odd)), "i");
        var entry = SuperDropWalker.Walk([top]).Entries.Single(e => e.Entry.Kind == SuperDropEntryKind.File).Entry;
        Assert.Equal("Top/Icon_x", entry.Path);
        Assert.Equal(odd, entry.Mac!.TrueName);
    }

    [Fact]
    public async Task TheWalkIsCancellable()
    {
        using var temp = new TempFolder();
        var top = Path.Combine(temp.Path, "Top");
        Directory.CreateDirectory(top);
        for (var i = 0; i < 50; i++) File.WriteAllText(Path.Combine(top, $"f{i}.txt"), "x");
        using var cancel = new CancellationTokenSource();
        cancel.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => SuperDropWalker.WalkAsync([top], cancel: cancel.Token));
    }

    [Fact]
    public void NothingToSendAndAMissingFileAreSaidInWords()
    {
        using var temp = new TempFolder();
        var empty = Path.Combine(temp.Path, "Empty");
        Directory.CreateDirectory(empty);
        Assert.Single(SuperDropWalker.Walk([empty]).Entries); // an empty folder is something to send
        Assert.Equal(SuperDropWalkFailureKind.Unreadable, Assert.Throws<SuperDropWalkException>(() => SuperDropWalker.Walk([Path.Combine(temp.Path, "nope.txt")])).Kind);
        Assert.Equal(SuperDropWalkFailureKind.NothingToSend, Assert.Throws<SuperDropWalkException>(() => SuperDropWalker.Walk([])).Kind);
    }

    [Fact]
    public void TwoTopLevelItemsOfOneNameAreNumberedOnTheWire()
    {
        using var temp = new TempFolder();
        Directory.CreateDirectory(Path.Combine(temp.Path, "one"));
        Directory.CreateDirectory(Path.Combine(temp.Path, "two"));
        File.WriteAllText(Path.Combine(temp.Path, "one", "notes.txt"), "1");
        File.WriteAllText(Path.Combine(temp.Path, "two", "notes.txt"), "2");
        var manifest = SuperDropWalker.Walk([Path.Combine(temp.Path, "one", "notes.txt"), Path.Combine(temp.Path, "two", "notes.txt")]);
        Assert.Equal(["notes.txt", "notes 2.txt"], manifest.Tops.Select(t => t.WireName).ToArray());
    }

    [Fact]
    public void AFileCarryingTheMacStreamSendsThatMacDataBack()
    {
        using var temp = new TempFolder();
        var file = Path.Combine(temp.Path, "Report.pdf");
        File.WriteAllText(file, "pdf");
        var values = new Dictionary<string, byte[]> { ["com.apple.metadata:_kMDItemUserTags"] = [1, 2, 3], ["com.apple.ResourceFork"] = new byte[3000] };
        var stream = new SuperDropMacStream(new SuperDropMacData { Mode = 0x1ED }, values, null);
        Assert.True(SuperDropStreams.Write(file, SuperDropStreams.Mac, stream.Encode()));

        var entry = Assert.Single(SuperDropWalker.Walk([file]).Entries);
        Assert.Equal(0x1ED, entry.Entry.Mac!.Mode);
        Assert.Equal([1, 2, 3], entry.Entry.Mac.Small["com.apple.metadata:_kMDItemUserTags"]);
        var big = Assert.Single(entry.Entry.Mac.Big);
        Assert.Equal("com.apple.ResourceFork", big.Name);
        Assert.Equal(3000, big.Size);
        Assert.Equal(3000, entry.BigValues![0].Length);
        Assert.Equal(3 + 3000, entry.Entry.StreamSize); // the file's own 3 bytes and the big value follow it
    }

    [Fact]
    public void ALinkDescribedByTheStreamGoesAsALinkOnlyWhenTheRuleAllowsIt()
    {
        using var temp = new TempFolder();
        var top = Path.Combine(temp.Path, "App");
        Directory.CreateDirectory(top);
        File.WriteAllText(Path.Combine(top, "real.txt"), "r");
        var good = Path.Combine(top, "link");
        File.WriteAllBytes(good, []);
        SuperDropStreams.Write(good, SuperDropStreams.Mac, new SuperDropMacStream(new SuperDropMacData(), new Dictionary<string, byte[]>(), "real.txt").Encode());
        var evil = Path.Combine(top, "evil");
        File.WriteAllBytes(evil, []);
        SuperDropStreams.Write(evil, SuperDropStreams.Mac, new SuperDropMacStream(new SuperDropMacData(), new Dictionary<string, byte[]>(), "../../outside").Encode());

        var manifest = SuperDropWalker.Walk([top]);
        Assert.Contains(manifest.Entries, e => e.Entry.Path == "App/link" && e.Entry.Kind == SuperDropEntryKind.Link && e.Entry.LinkTarget == "real.txt");
        Assert.DoesNotContain(manifest.Entries, e => e.Entry.Path == "App/evil");
        Assert.Equal(1, manifest.Links);
    }

    [Fact]
    public void TheVolumeIsAskedAndNeverGuessed()
    {
        using var temp = new TempFolder();
        var facts = SuperDropVolume.Read(temp.Path);
        Assert.True(facts.FreeBytes > 1024 * 1024);
        Assert.False(string.IsNullOrEmpty(facts.FileSystem));
        Assert.NotNull(facts.SupportsNamedStreams);
        Assert.Equal((1L << 32) - 1, SuperDropVolume.MaxFileSizeOf("FAT32"));
        Assert.Equal((1L << 32) - 1, SuperDropVolume.MaxFileSizeOf("fat"));
        Assert.Equal(long.MaxValue, SuperDropVolume.MaxFileSizeOf("exFAT"));
        Assert.Null(SuperDropVolume.MaxFileSizeOf("SomethingNew"));
        Assert.Null(SuperDropVolume.MaxFileSizeOf(null));
        _ = SuperDropVolume.Read(Path.Combine(temp.Path, "no", "such")); // "cannot tell" or the volume's room, never a crash
    }
}
