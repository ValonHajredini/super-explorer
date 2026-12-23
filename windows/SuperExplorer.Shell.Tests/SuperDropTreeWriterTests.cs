using System.Security.Cryptography;
using System.Text;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using static SuperExplorer.Shell.Tests.SuperDropDiskHelpers;

namespace SuperExplorer.Shell.Tests;

public class SuperDropTreeWriterTests
{
    private static string Sha(byte[] bytes) => Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant();

    private static async Task<SuperDropFileDone> Put(SuperDropTreeWriter writer, SuperDropPlannedEntry planned, byte[] bytes, int piece = 7000)
    {
        using var sink = writer.OpenFile(planned);
        for (var at = 0; at < bytes.Length; at += piece) await sink.WriteAsync(bytes.AsMemory(at, Math.Min(piece, bytes.Length - at)));
        return sink.Complete();
    }

    private static string Downloads(TempFolder temp)
    {
        var folder = Path.Combine(temp.Path, "Downloads");
        Directory.CreateDirectory(folder);
        return folder;
    }

    [Fact]
    public async Task ATreeIsWrittenCheckedAndLandedUnderTheFirstFreeNames()
    {
        using var temp = new TempFolder();
        var ledger = new SuperDropStagingLedger(temp.Path);
        var destination = Downloads(temp);
        Directory.CreateDirectory(Path.Combine(destination, "Photos")); // taken
        File.WriteAllText(Path.Combine(destination, "a.txt"), "mine");  // taken
        var data = RandomNumberGenerator.GetBytes(300_000);
        var entries = new[] { Plan(0, "Photos", SuperDropEntryKind.Folder), Plan(1, "Photos/big.bin", SuperDropEntryKind.File, data.Length), Plan(2, "a.txt", SuperDropEntryKind.File, 3) };
        var writer = SuperDropTreeWriter.Begin(destination, ledger);
        Assert.True(SuperDropTreeWriter.IsHolderName(Path.GetFileName(writer.Holder)));
        Assert.True(File.GetAttributes(writer.Holder).HasFlag(FileAttributes.Hidden));
        Assert.Contains(writer.Holder, ledger.Holders());
        writer.CreateFolder(entries[0]);
        var done = await Put(writer, entries[1], data);
        await Put(writer, entries[2], "abc"u8.ToArray());
        Assert.Equal(Sha(data), done.Sha256);
        // nothing shows under a final name before it is whole: only the two the person already had
        Assert.Equal(["Photos", "a.txt"], Directory.GetFileSystemEntries(destination).Select(p => Path.GetFileName(p)).Where(n => !SuperDropTreeWriter.IsHolderName(n)).Order(StringComparer.Ordinal).ToArray());
        Assert.Empty(Directory.GetFileSystemEntries(Path.Combine(destination, "Photos")));
        writer.FinishFolders();

        var landed = writer.Land(entries);

        Assert.Equal(Path.Combine(destination, "Photos 2"), landed["Photos"]);
        Assert.Equal(Path.Combine(destination, "a 2.txt"), landed["a.txt"]);
        Assert.Equal(data, File.ReadAllBytes(Path.Combine(destination, "Photos 2", "big.bin")));
        Assert.Equal("mine", File.ReadAllText(Path.Combine(destination, "a.txt")));
        Assert.DoesNotContain(Directory.GetFileSystemEntries(destination), p => SuperDropTreeWriter.IsHolderName(Path.GetFileName(p)));
        Assert.Empty(ledger.Holders());
    }

    [Fact]
    public async Task EveryFileGetsTheMarkOfTheWebAndDatesAndFlagsAreAppliedLast()
    {
        using var temp = new TempFolder();
        var destination = Downloads(temp);
        var when = new DateTimeOffset(2021, 3, 4, 5, 6, 7, TimeSpan.Zero);
        var mac = new SuperDropMacData { Created = when.AddDays(-9).ToUnixTimeMilliseconds(), Modified = when.ToUnixTimeMilliseconds(), Flags = SuperDropMacData.Hidden | SuperDropMacData.Locked };
        var folderMac = new SuperDropMacData { Modified = when.AddYears(-1).ToUnixTimeMilliseconds() };
        var entries = new[] { Plan(0, "Top", SuperDropEntryKind.Folder, mac: folderMac), Plan(1, "Top/f.txt", SuperDropEntryKind.File, 2, mac) };
        var writer = SuperDropTreeWriter.Begin(destination);
        writer.CreateFolder(entries[0]);
        await Put(writer, entries[1], "hi"u8.ToArray());
        writer.FinishFolders();
        var landed = writer.Land(entries);

        var file = Path.Combine(landed["Top"], "f.txt");
        Assert.Equal("[ZoneTransfer]\r\nZoneId=3\r\n", Encoding.ASCII.GetString(SuperDropStreams.Read(file, SuperDropStreams.Zone, 1000)!));
        Assert.Equal(when.UtcDateTime, File.GetLastWriteTimeUtc(file));
        Assert.Equal(when.AddDays(-9).UtcDateTime, File.GetCreationTimeUtc(file));
        var attributes = File.GetAttributes(file);
        Assert.True(attributes.HasFlag(FileAttributes.Hidden));
        Assert.True(attributes.HasFlag(FileAttributes.ReadOnly));
        Assert.Equal(when.AddYears(-1).UtcDateTime, Directory.GetLastWriteTimeUtc(landed["Top"]));
        Assert.Null(SuperDropStreams.Read(file, SuperDropStreams.Mac, 1000)); // a plain file gets no Mac stream
        File.SetAttributes(file, FileAttributes.Normal);
    }

    [Fact]
    public async Task MacDataIsKeptInTheStreamAndALinkArrivesAsASmallFile()
    {
        using var temp = new TempFolder();
        var destination = Downloads(temp);
        var mac = new SuperDropMacData { Mode = 0x1ED, Small = new Dictionary<string, byte[]> { ["com.apple.FinderInfo"] = [9, 9] }, Big = [new SuperDropBigAttribute("com.apple.ResourceFork", 4)] };
        var entries = new[] { Plan(0, "T", SuperDropEntryKind.Folder), Plan(1, "T/f", SuperDropEntryKind.File, 3, mac), Plan(2, "T/l", SuperDropEntryKind.Link, link: "f") };
        var writer = SuperDropTreeWriter.Begin(destination);
        writer.CreateFolder(entries[0]);
        var done = await Put(writer, entries[1], [1, 2, 3, 7, 7, 7, 7]);
        Assert.True(done.MacDataKept);
        writer.WriteLink(entries[2]);
        var landed = writer.Land(entries);

        var file = Path.Combine(landed["T"], "f");
        Assert.Equal([1, 2, 3], File.ReadAllBytes(file)); // only the file's own bytes
        var stream = SuperDropMacStream.Decode(SuperDropStreams.Read(file, SuperDropStreams.Mac, 100000)!)!;
        Assert.Equal(0x1ED, stream.Mac.Mode);
        Assert.Equal([9, 9], stream.Values["com.apple.FinderInfo"]);
        Assert.Equal([7, 7, 7, 7], stream.Values["com.apple.ResourceFork"]);
        var link = Path.Combine(landed["T"], "l");
        Assert.Equal(0, new FileInfo(link).Length);
        Assert.Equal("f", SuperDropMacStream.Decode(SuperDropStreams.Read(link, SuperDropStreams.Mac, 1000)!)!.Link);
    }

    [Fact]
    public void AJunctionPlantedInTheHolderIsRefusedAndNothingIsWrittenThroughIt()
    {
        using var temp = new TempFolder();
        using var outside = new TempFolder();
        var writer = SuperDropTreeWriter.Begin(Downloads(temp));
        var link = Junction(Path.Combine(writer.Holder, "evil"), outside.Path);
        try
        {
            Assert.Throws<SuperDropWriteException>(() => writer.CreateFolder(Plan(0, "evil", SuperDropEntryKind.Folder)));
            Assert.Throws<SuperDropWriteException>(() => writer.OpenFile(Plan(1, "evil/pwn.txt", SuperDropEntryKind.File, 1)));
            Assert.Throws<SuperDropWriteException>(() => writer.OpenFile(Plan(2, "evil/sub/pwn.txt", SuperDropEntryKind.File, 1)));
            Assert.Throws<SuperDropWriteException>(() => writer.OpenFile(Plan(3, "evil", SuperDropEntryKind.File, 1))); // the name is taken by the link
            Assert.Empty(Directory.GetFileSystemEntries(outside.Path));
        }
        finally
        {
            Directory.Delete(link); // the junction only
            writer.Abort();
        }
        Assert.Empty(Directory.GetFileSystemEntries(outside.Path));
    }

    [Fact]
    public async Task AFolderSwappedForAJunctionWhileTheTransferRunsIsCaught()
    {
        using var temp = new TempFolder();
        using var outside = new TempFolder();
        var writer = SuperDropTreeWriter.Begin(Downloads(temp));
        writer.CreateFolder(Plan(0, "dir", SuperDropEntryKind.Folder));
        await Put(writer, Plan(1, "dir/one.txt", SuperDropEntryKind.File, 1), [1]);
        Directory.Delete(Path.Combine(writer.Holder, "dir"), true);
        Junction(Path.Combine(writer.Holder, "dir"), outside.Path);
        try { Assert.Throws<SuperDropWriteException>(() => writer.OpenFile(Plan(2, "dir/two.txt", SuperDropEntryKind.File, 1))); }
        finally { Directory.Delete(Path.Combine(writer.Holder, "dir")); writer.Abort(); }
        Assert.Empty(Directory.GetFileSystemEntries(outside.Path));
    }

    [Fact]
    public async Task ThreeHundredCharacterPathsAreWrittenAndLanded()
    {
        using var temp = new TempFolder();
        var destination = Downloads(temp);
        var parts = Enumerable.Range(0, 5).Select(i => new string((char)('a' + i), 70)).ToList();
        var entries = new List<SuperDropPlannedEntry>();
        var path = "";
        foreach (var part in parts)
        {
            path = path.Length == 0 ? part : path + "/" + part;
            entries.Add(Plan(entries.Count, path, SuperDropEntryKind.Folder));
        }
        entries.Add(Plan(entries.Count, path + "/leaf.txt", SuperDropEntryKind.File, 4));
        var writer = SuperDropTreeWriter.Begin(destination);
        foreach (var folder in entries.Take(5)) writer.CreateFolder(folder);
        await Put(writer, entries[5], "deep"u8.ToArray());
        writer.FinishFolders();
        var landed = writer.Land(entries);
        var leaf = landed[parts[0]];
        foreach (var part in parts.Skip(1)) leaf = Path.Combine(leaf, part);
        leaf = Path.Combine(leaf, "leaf.txt");
        Assert.True(leaf.Length > 300);
        Assert.Equal("deep", File.ReadAllText(PathUtil.Extended(leaf)));
    }

    [Fact]
    public async Task ACancelLeavesNothingAtAll()
    {
        using var temp = new TempFolder();
        var ledger = new SuperDropStagingLedger(temp.Path);
        var destination = Downloads(temp);
        var writer = SuperDropTreeWriter.Begin(destination, ledger);
        writer.CreateFolder(Plan(0, "T", SuperDropEntryKind.Folder));
        await Put(writer, Plan(1, "T/ro.txt", SuperDropEntryKind.File, 3, new SuperDropMacData { Flags = SuperDropMacData.Locked }), "abc"u8.ToArray()); // a read-only file
        using (var half = writer.OpenFile(Plan(2, "T/half.bin", SuperDropEntryKind.File, 100000)))
        {
            await half.WriteAsync(new byte[5000]); // a cut transfer: open and half written
            writer.Abort();
        }
        Assert.Empty(Directory.GetFileSystemEntries(destination));
        Assert.Empty(ledger.Holders());
    }

    [Fact]
    public async Task AFailureWhileLandingTakesBackWhatLandedAndRemovesTheHolder()
    {
        using var temp = new TempFolder();
        var destination = Downloads(temp);
        var entries = new[] { Plan(0, "first.txt", SuperDropEntryKind.File, 1), Plan(1, "second.txt", SuperDropEntryKind.File, 1) };
        var writer = SuperDropTreeWriter.Begin(destination);
        await Put(writer, entries[0], [1]); // the second item was never written: landing fails after the first one landed
        Assert.ThrowsAny<IOException>(() => writer.Land(entries));
        Assert.Empty(Directory.GetFileSystemEntries(destination));
    }

    [Fact]
    public async Task APausedTransferContinuesWhereItStoppedAndTheHashCoversEverything()
    {
        using var temp = new TempFolder();
        var destination = Downloads(temp);
        var data = RandomNumberGenerator.GetBytes(100_000);
        var planned = Plan(0, "big.bin", SuperDropEntryKind.File, data.Length);
        var first = SuperDropTreeWriter.Begin(destination);
        var holder = first.Holder;
        using (var sink = first.OpenFile(planned))
        {
            await sink.WriteAsync(data.AsMemory(0, 60_000));
            sink.Flush();
        }
        first.Dispose(); // a pause keeps the holder

        var second = SuperDropTreeWriter.Reopen(destination, holder);
        using (var sink = second.OpenFile(planned, at: 40_000)) // the record said 40,000: the file is cut back to there
        {
            Assert.Equal(40_000, sink.Written);
            await sink.WriteAsync(data.AsMemory(40_000));
            Assert.Equal(Sha(data), sink.Complete().Sha256);
        }
        var landed = second.Land([planned]);
        Assert.Equal(data, File.ReadAllBytes(landed["big.bin"]));

        var third = SuperDropTreeWriter.Begin(destination);
        using (var sink = third.OpenFile(planned)) await sink.WriteAsync(new byte[10]);
        Assert.Throws<SuperDropWriteException>(() => third.OpenFile(planned, at: 50)); // a record that claims more than is on disk
        third.Abort();
    }

    [Fact]
    public void AHolderOfAnotherFolderOrANonHolderIsNeverReopened()
    {
        using var temp = new TempFolder();
        var destination = Downloads(temp);
        var other = Path.Combine(temp.Path, "Other");
        Directory.CreateDirectory(other);
        var writer = SuperDropTreeWriter.Begin(other);
        Assert.Throws<SuperDropWriteException>(() => SuperDropTreeWriter.Reopen(destination, writer.Holder));
        Directory.CreateDirectory(Path.Combine(destination, "Documents"));
        Assert.Throws<SuperDropWriteException>(() => SuperDropTreeWriter.Reopen(destination, Path.Combine(destination, "Documents")));
        writer.Abort();
    }

    [Fact]
    public async Task TheListChecksAndNamesFeedTheWriterEndToEnd()
    {
        using var temp = new TempFolder();
        var destination = Downloads(temp);
        var entries = new List<SuperDropEntry>
        {
            new("Dir: one", SuperDropEntryKind.Folder), new("Dir: one/a?.txt", SuperDropEntryKind.File, 2), new("CON", SuperDropEntryKind.File, 1), new("trail.", SuperDropEntryKind.File, 1),
        };
        var offer = new SuperDropMessage.Offer("abc", 3, 1, 4, 3, [new SuperDropOfferItem("Dir: one", true), new SuperDropOfferItem("CON"), new SuperDropOfferItem("trail.")]);
        var list = new SuperDropList(offer, SuperDropNameRules.Windows, destination.Length);
        Assert.Null(list.Add(0, entries, true));
        var writer = SuperDropTreeWriter.Begin(destination);
        foreach (var p in list.Entries)
        {
            if (p.Entry.Kind == SuperDropEntryKind.Folder) writer.CreateFolder(p);
            else await Put(writer, p, new byte[p.Entry.Size]);
        }
        writer.FinishFolders();
        var landed = writer.Land(list.Entries);
        Assert.Equal(3, landed.Count);
        Assert.All(landed.Values, v => Assert.True(File.Exists(PathUtil.Extended(v)) || Directory.Exists(PathUtil.Extended(v))));
        Assert.DoesNotContain(landed.Values, v => Path.GetFileName(v).Contains(':') || Path.GetFileName(v).EndsWith('.'));
    }

    [Fact]
    public async Task ATreeNeverOverwritesAnItemOfTheSameName()
    {
        using var temp = new TempFolder();
        var destination = Downloads(temp);
        File.WriteAllText(Path.Combine(destination, "x.txt"), "first");
        File.WriteAllText(Path.Combine(destination, "x 2.txt"), "second");
        var planned = Plan(0, "x.txt", SuperDropEntryKind.File, 1);
        var writer = SuperDropTreeWriter.Begin(destination);
        await Put(writer, planned, [5]);
        var landed = writer.Land([planned]);
        Assert.Equal(Path.Combine(destination, "x 3.txt"), landed["x.txt"]);
        Assert.Equal("first", File.ReadAllText(Path.Combine(destination, "x.txt")));
        Assert.Equal("second", File.ReadAllText(Path.Combine(destination, "x 2.txt")));
    }

    [Fact]
    public async Task AFileOfTheWrongLengthIsRefusedAtTheEnd()
    {
        using var temp = new TempFolder();
        var destination = Downloads(temp);
        var writer = SuperDropTreeWriter.Begin(destination);
        using var sink = writer.OpenFile(Plan(0, "a.bin", SuperDropEntryKind.File, 10));
        await sink.WriteAsync(new byte[9]);
        Assert.Throws<SuperDropWriteException>(() => sink.Complete());
        writer.Abort();
    }

    // ------------------------------------------------------------------ the ledger

    private static void WriteLedger(SuperDropStagingLedger ledger, params (string Holder, int Pid, long Started)[] rows)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(ledger.FilePath)!);
        var items = rows.Select(r => $"{{\"holder\":{System.Text.Json.JsonSerializer.Serialize(r.Holder)},\"pid\":{r.Pid},\"started\":{r.Started}}}");
        File.WriteAllText(ledger.FilePath, "{\"version\":1,\"holders\":[" + string.Join(',', items) + "]}");
    }

    [Fact]
    public void ACrashsLeftoversAreSweptExactlyAndPausedHoldersAreKept()
    {
        using var temp = new TempFolder();
        var destination = Downloads(temp);
        var ledger = new SuperDropStagingLedger(temp.Path);
        var crashed = Path.Combine(destination, ".se-crashed");
        var paused = Path.Combine(destination, ".se-paused");
        var innocent = Path.Combine(destination, ".se-someone-elses"); // looks like a holder, is in no ledger: never touched
        foreach (var f in new[] { crashed, paused, innocent }) { Directory.CreateDirectory(f); File.WriteAllText(Path.Combine(f, "part.bin"), "x"); }
        File.SetAttributes(Path.Combine(crashed, "part.bin"), FileAttributes.ReadOnly);
        WriteLedger(ledger, (crashed, 999_999, 1), (paused, 999_999, 1), (Path.Combine(destination, ".se-already-gone"), 999_999, 1));

        var removed = ledger.Sweep(keep: holder => holder == paused);

        Assert.Equal([crashed], removed);
        Assert.False(Directory.Exists(crashed));
        Assert.True(Directory.Exists(paused));
        Assert.True(Directory.Exists(innocent));
        Assert.Equal([paused], ledger.Holders());
    }

    [Fact]
    public void AHolderOfALiveProcessIsNeverSwept()
    {
        using var temp = new TempFolder();
        var ledger = new SuperDropStagingLedger(temp.Path);
        var writer = SuperDropTreeWriter.Begin(Downloads(temp), ledger); // registered with our own pid and start time
        Assert.Empty(ledger.Sweep());
        Assert.True(Directory.Exists(writer.Holder));
        writer.Abort();
        Assert.False(Directory.Exists(writer.Holder));
    }

    [Fact]
    public void ADamagedLedgerReadsAsNothingAndAnUnknownRowCostsNoGoodRow()
    {
        using var temp = new TempFolder();
        var ledger = new SuperDropStagingLedger(temp.Path);
        Directory.CreateDirectory(Path.GetDirectoryName(ledger.FilePath)!);
        File.WriteAllText(ledger.FilePath, "{not json");
        Assert.Empty(ledger.Holders());
        File.WriteAllText(ledger.FilePath, "{\"version\":1,\"holders\":[{\"x\":1},{\"holder\":\"C:\\\\a\",\"pid\":5,\"started\":6}]}");
        Assert.Equal(["C:\\a"], ledger.Holders());
    }
}
