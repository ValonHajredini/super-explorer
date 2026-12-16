using System.IO.Compression;
using System.Text;

namespace SuperExplorer.Core.Tests;

/// <summary>The ZIP reader, the zip-slip rules, the extractor and compress, on real files in a throwaway folder.</summary>
public sealed class ArchiveTests : IDisposable
{
    private readonly Scratch temp = new();
    public void Dispose() => temp.Dispose();

    private string Out => Directory.CreateDirectory(temp.At("out")).FullName;

    private static ZipException Refused(Action action) => Assert.Throws<ZipException>(action);

    private string Zip(ZipFixture zip, string name = "site.zip") => zip.Save(temp.At(name));

    // not even the hidden working folder is left
    private void AssertNothingMade() => Assert.Empty(Directory.EnumerateFileSystemEntries(Out));

    // MARK: reading

    [Fact]
    public void ReadsTheTableOfContentsNamesSizesAndFlags()
    {
        var path = Zip(new ZipFixture().Folder("docs").File("docs/a.txt", "hello", deflate: true).File("é.txt", "x")
            .Link("docs/l", "a.txt"));
        using var stream = ZipExtractor.OpenArchive(path);
        var entries = ZipReader.ReadAll(stream);
        Assert.Equal(["docs/", "docs/a.txt", "é.txt", "docs/l"], entries.Select(e => e.Name));
        Assert.True(entries[0].IsDirectory);
        Assert.Equal(5UL, entries[1].Size);
        Assert.Equal((ushort)8, entries[1].Method);
        Assert.True(entries[3].IsSymlink);
    }

    [Fact]
    public void ReadsAnArchiveWithAStubInFrontAndAZip64Directory()
    {
        var path = temp.At("stub.zip");
        new ZipFixture().File("a/x.txt", "abc").Save(path, stub: 300);
        using (var stream = ZipExtractor.OpenArchive(path))
        {
            var entries = ZipReader.ReadAll(stream, out var stub);
            Assert.Equal(300, stub);
            Assert.Equal("a/x.txt", Assert.Single(entries).Name);
        }
        var result = ZipExtractor.Extract(path, Out);
        Assert.Equal("abc", File.ReadAllText(Path.Combine(result.Folder, "x.txt")));

        new ZipFixture().File("a/x.txt", "abc").Save(path, zip64: true);
        using var big = ZipExtractor.OpenArchive(path);
        Assert.Equal("a/x.txt", Assert.Single(ZipReader.ReadAll(big)).Name);
    }

    [Fact]
    public void ANonZipAndACutOffZipAreRefusedInWords()
    {
        File.WriteAllText(temp.At("not.zip"), "this is not an archive at all, just text");
        Assert.Equal(ZipErrorKind.NotAZip, Refused(() => ZipExtractor.Extract(temp.At("not.zip"), Out)).Kind);
        var good = new ZipFixture().File("a.txt", "x").Build();
        File.WriteAllBytes(temp.At("cut.zip"), good[..(good.Length - 30)]);
        Assert.Equal(ZipErrorKind.NotAZip, Refused(() => ZipExtractor.Extract(temp.At("cut.zip"), Out)).Kind);
        AssertNothingMade();
        Assert.Contains("isn’t a ZIP", ArchiveText.Sentence(new ZipException(ZipErrorKind.NotAZip)));
    }

    // MARK: the rules on names

    [Theory]
    [InlineData("../evil.txt", ZipUnsafeReason.ParentTraversal)]
    [InlineData("a/../../evil.txt", ZipUnsafeReason.ParentTraversal)]
    [InlineData("..\\evil.txt", ZipUnsafeReason.ParentTraversal)]
    [InlineData("a\\..\\..\\evil.txt", ZipUnsafeReason.ParentTraversal)]
    [InlineData(".. /evil.txt", ZipUnsafeReason.ParentTraversal)]
    [InlineData("/etc/passwd", ZipUnsafeReason.AbsolutePath)]
    [InlineData("\\Windows\\win.ini", ZipUnsafeReason.AbsolutePath)]
    [InlineData("C:\\Windows\\evil.txt", ZipUnsafeReason.AbsolutePath)]
    [InlineData("C:evil.txt", ZipUnsafeReason.AbsolutePath)]
    [InlineData("a.txt:stream", ZipUnsafeReason.AbsolutePath)]
    [InlineData("a\0b.txt", ZipUnsafeReason.NulByte)]
    public void NamesThatLeaveTheFolderAreRefused(string name, ZipUnsafeReason reason)
    {
        var (parts, error, why) = ZipPaths.Components(name);
        Assert.Null(parts);
        Assert.Equal(ZipErrorKind.Unsafe, error);
        Assert.Equal(reason, why);
    }

    [Theory]
    [InlineData("CON")]
    [InlineData("a/nul.txt")]
    [InlineData("a/b?.txt")]
    [InlineData("a/trailing.")]
    public void NamesWindowsCannotGiveAreRefusedToo(string name) =>
        Assert.Equal(ZipErrorKind.BadName, ZipPaths.Components(name).Error);

    [Fact]
    public void PlainNamesAreSplitAndDotsDropped()
    {
        Assert.Equal(["a", "b", "c.txt"], ZipPaths.Components("./a//b\\c.txt").Parts);
        Assert.Empty(ZipPaths.Components("./").Parts!);
    }

    [Fact]
    public void LinkRules()
    {
        var none = new HashSet<string>();
        Assert.Null(ZipPaths.LinkProblem("sibling.txt", ["d", "l"], none));
        Assert.Null(ZipPaths.LinkProblem("../up.txt", ["d", "l"], none));
        Assert.Equal(ZipUnsafeReason.LinkPointsOut, ZipPaths.LinkProblem("../../out", ["d", "l"], none));
        Assert.Equal(ZipUnsafeReason.LinkPointsOut, ZipPaths.LinkProblem("..\\..\\out", ["d", "l"], none));
        Assert.Equal(ZipUnsafeReason.LinkPointsOut, ZipPaths.LinkProblem("C:\\Windows", ["l"], none));
        Assert.Equal(ZipUnsafeReason.LinkPointsOut, ZipPaths.LinkProblem("/etc", ["l"], none));
        // a lone top folder is the result: a link may not leave it even to come back
        Assert.Equal(ZipUnsafeReason.LinkPointsOut, ZipPaths.LinkProblem("../top/x", ["top", "l"], none, floor: 1));
        // through another link of the archive
        Assert.Equal(ZipUnsafeReason.LinkPointsOut, ZipPaths.LinkProblem("other/x", ["l"], new HashSet<string> { "OTHER" }));
        Assert.True(ZipPaths.RunsThroughLink(["Link", "x"], new HashSet<string> { "LINK" }));
    }

    // MARK: hostile archives are refused whole

    public static TheoryData<string> HostileNames => new()
    {
        "../evil.txt", "a/../../evil.txt", "..\\evil.txt", "/abs.txt", "C:\\evil.txt", "ok.txt:stream", "CON", "x/aux.txt",
    };

    [Theory]
    [MemberData(nameof(HostileNames))]
    public void AHostileArchiveIsRefusedWholeAndNothingIsWritten(string name)
    {
        // the good entry comes first: refusing "whole" means it is not written either
        var path = Zip(new ZipFixture().File("good/ok.txt", "fine").File(name, "evil"));
        var error = Refused(() => ZipExtractor.Extract(path, Out));
        Assert.True(error.Kind is ZipErrorKind.Unsafe or ZipErrorKind.BadName);
        AssertNothingMade();
        Assert.False(File.Exists(temp.At("evil.txt")));
        Assert.Contains(ArchiveText.Short(name), ArchiveText.Sentence(error));
    }

    [Fact]
    public void ALinkThatLeavesTheFolderIsRefusedWhole()
    {
        var path = Zip(new ZipFixture().File("top/a.txt", "a").Link("top/escape", "../../outside").File("top/b.txt", "b"));
        var error = Refused(() => ZipExtractor.Extract(path, Out));
        Assert.Equal(ZipUnsafeReason.LinkPointsOut, error.Reason);
        Assert.Contains("outside the extracted folder", ArchiveText.Sentence(error));
        AssertNothingMade();

        foreach (var target in new[] { "C:\\Windows\\System32", "/etc/passwd", "top/../../x", "" })
        {
            path = Zip(new ZipFixture().File("top/a.txt", "a").Link("top/l", target));
            Assert.Equal(ZipErrorKind.Unsafe, Refused(() => ZipExtractor.Extract(path, Out)).Kind);
        }
        AssertNothingMade();
    }

    [Fact]
    public void AnEntryWrittenThroughALinkOfTheArchiveIsRefused()
    {
        var path = Zip(new ZipFixture().Link("link", "sub").Folder("sub").File("link/payload.txt", "p"));
        Assert.Equal(ZipUnsafeReason.WritesThroughLink, Refused(() => ZipExtractor.Extract(path, Out)).Reason);
        // in other letters too: Windows names are case-insensitive
        path = Zip(new ZipFixture().Link("Link", "sub").Folder("sub").File("LINK/payload.txt", "p"));
        Assert.Equal(ZipUnsafeReason.WritesThroughLink, Refused(() => ZipExtractor.Extract(path, Out)).Reason);
        // a link and a folder of one name
        path = Zip(new ZipFixture().Link("x", "y").Folder("x").File("y", "y"));
        Assert.Equal(ZipUnsafeReason.WritesThroughLink, Refused(() => ZipExtractor.Extract(path, Out)).Reason);
        AssertNothingMade();
    }

    [Fact]
    public void EncryptedAndUnknownMethodsAreRefusedInWords()
    {
        var path = Zip(new ZipFixture().Add(new ZipFixture.Item("secret.txt", Encoding.UTF8.GetBytes("s"), Encrypted: true)));
        var error = Refused(() => ZipExtractor.Extract(path, Out));
        Assert.Equal(ZipErrorKind.Encrypted, error.Kind);
        Assert.Contains("password-protected", ArchiveText.Sentence(error));
        path = Zip(new ZipFixture().Add(new ZipFixture.Item("a.bz2", Encoding.UTF8.GetBytes("s"), Method: 12)));
        Assert.Equal(ZipErrorKind.UnsupportedMethod, Refused(() => ZipExtractor.Extract(path, Out)).Kind);
        AssertNothingMade();
    }

    [Fact]
    public void ABombThatInflatesPastItsSizeAndAWrongCheckSumLeaveNothing()
    {
        // 5 MB of zeros that the table says are 10 bytes
        var path = Zip(new ZipFixture().File("ok.txt", "fine").Add(
            new ZipFixture.Item("bomb.bin", new byte[5_000_000], Deflate: true, DeclaredSize: 10)));
        Assert.Equal(ZipErrorKind.Damaged, Refused(() => ZipExtractor.Extract(path, Out)).Kind);
        AssertNothingMade();
        path = Zip(new ZipFixture().Add(new ZipFixture.Item("a.txt", Encoding.UTF8.GetBytes("abc"), Crc: 12345)));
        Assert.Equal(ZipErrorKind.Damaged, Refused(() => ZipExtractor.Extract(path, Out)).Kind);
        AssertNothingMade();
    }

    [Fact]
    public void TooDeepAPathIsRefused()
    {
        var path = Zip(new ZipFixture().File(string.Join('/', Enumerable.Repeat("d", ZipPaths.DepthLimit + 1)) + "/f.txt"));
        Assert.Equal(ZipErrorKind.CannotWrite, Refused(() => ZipExtractor.Extract(path, Out)).Kind);
    }

    // MARK: extracting

    [Fact]
    public void ALoneTopFolderIsTheResultAndSeveralItemsGetAFolderNamedAfterTheArchive()
    {
        var lone = Zip(new ZipFixture().Folder("fonts").File("fonts/a.ttf", "A", deflate: true).File("fonts/sub/b.ttf", "B"), "fonts.zip");
        var result = ZipExtractor.Extract(lone, Out);
        Assert.Equal(Path.Combine(Out, "fonts"), result.Folder);
        Assert.Equal("A", File.ReadAllText(Path.Combine(result.Folder, "a.ttf")));
        Assert.Equal("B", File.ReadAllText(Path.Combine(result.Folder, "sub", "b.ttf")));
        Assert.False(Directory.Exists(Path.Combine(result.Folder, "fonts")));

        var several = Zip(new ZipFixture().File("one.txt", "1").File("two/2.txt", "2"), "Site.v2.zip");
        var made = ZipExtractor.Extract(several, Out);
        Assert.Equal(Path.Combine(Out, "Site.v2"), made.Folder);
        Assert.True(File.Exists(Path.Combine(made.Folder, "two", "2.txt")));
        // no working folder is left in the destination
        Assert.DoesNotContain(Directory.EnumerateFileSystemEntries(Out), p => Path.GetFileName(p).StartsWith(ZipExtractor.HolderPrefix));
    }

    [Fact]
    public void ItNeverTouchesWhatIsThereAndAlwaysMakesOneNewFolder()
    {
        var path = Zip(new ZipFixture().File("a.txt", "from the archive"), "docs.zip");
        Directory.CreateDirectory(temp.At("out/docs"));
        File.WriteAllText(temp.At("out/docs/a.txt"), "mine");
        var first = ZipExtractor.Extract(path, Out);
        Assert.Equal(Path.Combine(Out, "docs (2)"), first.Folder);
        Assert.Equal("mine", File.ReadAllText(temp.At("out/docs/a.txt")));
        var second = ZipExtractor.Extract(path, Out);
        Assert.Equal(Path.Combine(Out, "docs (3)"), second.Folder);
        Assert.Equal("from the archive", File.ReadAllText(Path.Combine(second.Folder, "a.txt")));
    }

    [Fact]
    public void MacMetadataIsNeitherShownNorExtracted()
    {
        var path = Zip(new ZipFixture().File("proj/a.txt", "a").File("__MACOSX/proj/._a.txt", "meta").File("proj/._b", "meta").File("proj/b", "b"), "proj.zip");
        var result = ZipExtractor.Extract(path, Out);
        Assert.Equal(["a.txt", "b"], Directory.GetFiles(result.Folder).Select(Path.GetFileName).Order());
        Assert.False(Directory.Exists(temp.At("out/__MACOSX")));
    }

    [Fact]
    public void ACancelLeavesNothingBehind()
    {
        var big = new byte[3_000_000];
        new Random(1).NextBytes(big);
        var path = Zip(new ZipFixture().Bytes("pack/one.bin", big).Bytes("pack/two.bin", big), "pack.zip");
        TransferTracker? tracker = null;
        // cancelled from inside the copy, right after the first megabyte (no clock, no second thread)
        tracker = new TransferTracker(0) { Reported = s => { if (s.BytesDone > 1_000_000) tracker!.Cancel(); } };
        Assert.ThrowsAny<OperationCanceledException>(() => ZipExtractor.Extract(path, Out, tracker));
        AssertNothingMade();
    }

    [Fact]
    public void TheDownloadMarkIsCopiedOntoEveryExtractedFile()
    {
        var path = Zip(new ZipFixture().File("dl/a.txt", "a").File("dl/sub/b.txt", "b"), "dl.zip");
        const string mark = "[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=https://example.invalid/dl.zip\r\n";
        File.WriteAllText(path + ":Zone.Identifier", mark);
        var result = ZipExtractor.Extract(path, Out);
        foreach (var file in new[] { "a.txt", "sub\\b.txt" })
            Assert.Equal(mark, File.ReadAllText(Path.Combine(result.Folder, file) + ":Zone.Identifier"));
        // an archive that was not downloaded marks nothing
        var plain = Zip(new ZipFixture().File("p/x.txt", "x"), "p.zip");
        var made = ZipExtractor.Extract(plain, Out);
        Assert.Null(ZipExtractor.MarkOf(Path.Combine(made.Folder, "x.txt")));
    }

    [Fact]
    public void AnInwardLinkIsMadeOrSkippedButNeverEscapes()
    {
        var path = Zip(new ZipFixture().File("l/a.txt", "a").Link("l/alias", "a.txt"), "l.zip");
        var result = ZipExtractor.Extract(path, Out);
        // making a link needs Developer Mode or an administrator: either it is there and points inside, or it is counted as skipped
        var alias = Path.Combine(result.Folder, "alias");
        if (result.LinksSkipped == 0) Assert.Equal("a", File.ReadAllText(alias));
        else Assert.False(File.Exists(alias));
        Assert.Equal("a", File.ReadAllText(Path.Combine(result.Folder, "a.txt")));
    }

    [Fact]
    public void TheFolderNameOfAnArchive()
    {
        Assert.Equal("fonts", ZipExtractor.FolderName("fonts.zip"));
        Assert.Equal("Site.v2", ZipExtractor.FolderName("Site.v2.zip"));
        Assert.Equal("Archive", ZipExtractor.FolderName(".zip"));
        Assert.Equal("Archive", ZipExtractor.FolderName("a?.zip"));
        Assert.True(ZipNames.IsArchive("x.JAR"));
        Assert.False(ZipNames.IsArchive("x.txt"));
    }

    // MARK: compress

    [Fact]
    public void CompressMakesNameZipBesideTheItemAndNeverReplacesOne()
    {
        temp.File("src/Folder/a.txt", "a");
        temp.File("src/Folder/sub/b.txt", "bb");
        Directory.CreateDirectory(temp.At("src/Folder/empty"));
        temp.File("src/note.txt", "n");
        var one = ZipCompressor.Compress([temp.At("src/Folder")]);
        Assert.Equal(temp.At("src/Folder.zip"), one);
        using (var zip = ZipFile.OpenRead(one))
            Assert.Equal(["Folder/", "Folder/a.txt", "Folder/empty/", "Folder/sub/", "Folder/sub/b.txt"], zip.Entries.Select(e => e.FullName).Order());

        var two = ZipCompressor.Compress([temp.At("src/Folder"), temp.At("src/note.txt")]);
        Assert.Equal(temp.At("src/Archive.zip"), two);
        var again = ZipCompressor.Compress([temp.At("src/Folder"), temp.At("src/note.txt")]);
        Assert.Equal(temp.At("src/Archive (2).zip"), again);
        Assert.Equal(temp.At("src/Folder (2).zip"), ZipCompressor.Compress([temp.At("src/Folder")]));
        Assert.True(File.Exists(two));
        using (var zip = ZipFile.OpenRead(two)) Assert.Contains("note.txt", zip.Entries.Select(e => e.FullName));
        Assert.DoesNotContain(Directory.EnumerateFileSystemEntries(temp.At("src")), p => Path.GetFileName(p).StartsWith(CompressPlan.HolderPrefix));
    }

    [Fact]
    public void AFileLosesItsExtensionInTheArchiveNameAndAFolderKeepsItsName()
    {
        temp.File("src/report.final.pdf");
        Directory.CreateDirectory(temp.At("src/v1.2"));
        Assert.Equal("report.final.zip", CompressPlan.ArchiveName([temp.At("src/report.final.pdf")]));
        Assert.Equal("v1.2.zip", CompressPlan.ArchiveName([temp.At("src/v1.2")]));
        Assert.Equal("Archive (2).zip", CompressPlan.Numbered("Archive.zip", 2));
    }

    [Fact]
    public void CompressThenExtractGivesTheSameFiles()
    {
        temp.File("src/Photos/a.txt", new string('a', 100_000));
        temp.File("src/Photos/ü ö/b.txt", "b");
        var zip = ZipCompressor.Compress([temp.At("src/Photos")]);
        var result = ZipExtractor.Extract(zip, Out);
        Assert.Equal(Path.Combine(Out, "Photos"), result.Folder);
        Assert.Equal(new string('a', 100_000), File.ReadAllText(Path.Combine(result.Folder, "a.txt")));
        Assert.Equal("b", File.ReadAllText(Path.Combine(result.Folder, "ü ö", "b.txt")));
    }

    [Fact]
    public void CompressLeavesOutItemsInsideOthersAndRefusesTwoOfOneName()
    {
        var sources = CompressPlan.Sources([temp.At("a\\b"), temp.At("a"), temp.At("a"), temp.At("c.txt")]);
        Assert.Equal([temp.At("a"), temp.At("c.txt")], sources);
        Assert.Equal("a.zip", CompressPlan.ArchiveName([temp.At("a")]));
        Assert.Equal("Archive.zip", CompressPlan.ArchiveName(sources));
        temp.File("x/same.txt");
        temp.File("y/same.txt");
        Assert.Throws<IOException>(() => ZipCompressor.Compress([temp.At("x/same.txt"), temp.At("y/same.txt")]));
        Assert.Empty(Directory.GetFiles(temp.At("x"), "*.zip"));
    }

    [Fact]
    public void ACancelledCompressLeavesNoArchiveAndNoWorkingFolder()
    {
        var big = new byte[2_000_000];
        new Random(2).NextBytes(big);
        Directory.CreateDirectory(temp.At("big"));
        File.WriteAllBytes(temp.At("big/one.bin"), big);
        File.WriteAllBytes(temp.At("big/two.bin"), big);
        TransferTracker? tracker = null;
        tracker = new TransferTracker(0) { Reported = s => { if (s.BytesDone > 500_000) tracker!.Cancel(); } };
        Assert.ThrowsAny<OperationCanceledException>(() => ZipCompressor.Compress([temp.At("big")], tracker));
        Assert.Empty(Directory.GetFileSystemEntries(temp.Path).Where(p => p.EndsWith(".zip") || Path.GetFileName(p).StartsWith(".se-")));
    }
}
