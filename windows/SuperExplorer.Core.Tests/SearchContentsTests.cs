using System.Text;

namespace SuperExplorer.Core.Tests;

public class TextSnifferTests
{
    private static byte[] Bytes(string text, Encoding encoding) => encoding.GetBytes(text);

    [Fact]
    public void BinaryExtensionsAreNeverOpened()
    {
        foreach (var ext in new[] { "png", "exe", "dll", "zip", "pdf", "docx", "mp4", "sqlite" }) Assert.True(TextSniffer.IsBinaryExtension(ext), ext);
        foreach (var ext in new[] { "txt", "md", "json", "svg", "csv", "xml", "cs", "" }) Assert.False(TextSniffer.IsBinaryExtension(ext), ext);
    }

    [Fact]
    public void ANulInTheFirst8KbMeansBinary()
    {
        var bytes = new byte[100];
        Array.Fill(bytes, (byte)'a');
        Assert.False(TextSniffer.LooksBinary(bytes));
        bytes[40] = 0;
        Assert.True(TextSniffer.LooksBinary(bytes));
        var late = new byte[SearchBytes + 100];
        Array.Fill(late, (byte)'a');
        late[SearchBytes + 10] = 0; // after the sniffed part
        Assert.False(TextSniffer.LooksBinary(late));
    }

    private const int SearchBytes = TextSniffer.SniffBytes;

    [Fact]
    public void KnownHeadersAndControlCharactersMeanBinary()
    {
        Assert.True(TextSniffer.LooksBinary("%PDF-1.7 text text"u8));
        Assert.True(TextSniffer.LooksBinary([0x50, 0x4B, 0x03, 0x04, 0x41, 0x41]));
        Assert.True(TextSniffer.LooksBinary([0xFF, 0xD8, 0xFF, 0xE0, 0x41]));
        var controls = new byte[100];
        for (var i = 0; i < controls.Length; i++) controls[i] = i % 4 == 0 ? (byte)1 : (byte)'x';
        Assert.True(TextSniffer.LooksBinary(controls));
        Assert.False(TextSniffer.LooksBinary("tab\there\r\nline\u001b[0m"u8));
    }

    [Fact]
    public void Utf8WithAndWithoutABomIsRead()
    {
        Assert.Equal("héllo wörld", TextSniffer.Decode(Bytes("héllo wörld", new UTF8Encoding(false))));
        Assert.Equal("héllo", TextSniffer.Decode([.. Encoding.UTF8.GetPreamble(), .. "héllo"u8.ToArray()]));
    }

    [Fact]
    public void Utf16NeedsABomAndBothByteOrdersAreRead()
    {
        Assert.Equal("naïve text", TextSniffer.Decode([.. Encoding.Unicode.GetPreamble(), .. Encoding.Unicode.GetBytes("naïve text")]));
        Assert.Equal("naïve text", TextSniffer.Decode([.. Encoding.BigEndianUnicode.GetPreamble(), .. Encoding.BigEndianUnicode.GetBytes("naïve text")]));
        // without a BOM the zero bytes say binary
        Assert.Null(TextSniffer.Decode(Encoding.Unicode.GetBytes("plain text")));
        // UTF-32 is not read
        Assert.Null(TextSniffer.Decode([0xFF, 0xFE, 0, 0, 0x41, 0, 0, 0]));
    }

    [Fact]
    public void BytesThatAreNotUtf8AreWindows1252()
    {
        // 0xE9 is é, 0x80 the euro sign, 0x93 / 0x94 the curly quotes
        Assert.Equal("café € “x”", TextSniffer.Decode([(byte)'c', (byte)'a', (byte)'f', 0xE9, 0x20, 0x80, 0x20, 0x93, (byte)'x', 0x94]));
    }

    [Fact]
    public void EmptyAndBinaryAreNotText()
    {
        Assert.Null(TextSniffer.Decode([]));
        Assert.Null(TextSniffer.Decode([1, 2, 0, 3, 4]));
    }
}

public class ContentScannerTests
{
    [Fact]
    public void ABlankQueryOrNothingButAccentsMatchesNothing()
    {
        Assert.Null(ContentScanner.Create("   "));
        Assert.Null(ContentScanner.Create("́"));
    }

    [Fact]
    public void CountsMatchesAndSaysTheFirstLine()
    {
        var found = ContentScanner.Create("needle")!.Scan("hay\nmore hay\nthe NEEDLE is here\r\nand another needle, and Needle\n");
        Assert.NotNull(found);
        Assert.Equal(3, found.Count);
        Assert.Equal(3, found.Line);
        Assert.Equal("the NEEDLE is here", found.Snippet);
    }

    [Fact]
    public void NothingFoundIsNull()
    {
        Assert.Null(ContentScanner.Create("needle")!.Scan("hay and straw"));
    }

    [Fact]
    public void IgnoresCaseAccentsAndUnicodeForm()
    {
        var scanner = ContentScanner.Create("resume")!;
        Assert.Equal(1, scanner.Scan("my Résumé is long")!.Count);
        Assert.Equal(1, scanner.Scan("my Résumé is long")!.Count);
        Assert.Equal(1, ContentScanner.Create("RÉSUMÉ")!.Scan("send the resume")!.Count);
        Assert.Equal(1, ContentScanner.Create("strasse")!.Scan("die Straße")!.Count);
    }

    [Fact]
    public void ASnippetHasAboutTwentyEightCharactersBeforeAndNinetyAfter()
    {
        var text = new string('a', 100) + " NEEDLE " + new string('b', 200);
        var found = ContentScanner.Create("needle")!.Scan(text)!;
        Assert.StartsWith("…", found.Snippet);
        Assert.EndsWith("…", found.Snippet);
        var core = found.Snippet.Trim('…');
        Assert.Equal(ContentScanner.Before, core.IndexOf("NEEDLE", StringComparison.Ordinal));
        Assert.Equal(ContentScanner.Before + "NEEDLE".Length + ContentScanner.After, core.Length);
    }

    [Fact]
    public void AShortLineIsNotCut()
    {
        Assert.Equal("a needle b", ContentScanner.Create("needle")!.Scan("a needle b")!.Snippet);
    }

    [Fact]
    public void WhitespaceInASnippetCollapses()
    {
        Assert.Equal("a needle b c", ContentScanner.Create("needle")!.Scan("\t\t  a   needle \t b\t c   ")!.Snippet);
    }

    [Fact]
    public void ALineWithAccentsGetsItsSnippetFromTheOriginalText()
    {
        var found = ContentScanner.Create("resume")!.Scan("première ligne\nvoici mon Résumé complet")!;
        Assert.Equal(2, found.Line);
        Assert.Equal("voici mon Résumé complet", found.Snippet);
        var marks = ContentScanner.Create("resume")!.Marks(found.Snippet);
        Assert.Equal(["Résumé"], marks.Select(m => found.Snippet.Substring(m.Start, m.Length)));
    }

    [Fact]
    public void ALineOfMegabytesIsLookedAtInPieces()
    {
        var line = new string('x', 200_000) + "needle" + new string('y', 5);
        var found = ContentScanner.Create("needle")!.Scan(line)!;
        Assert.Equal(1, found.Count);
    }

    [Fact]
    public void ScanReadsBytesThroughTheSniffer()
    {
        var scanner = ContentScanner.Create("needle")!;
        Assert.Equal(1, scanner.Scan("a needle"u8)!.Count);
        Assert.Null(scanner.Scan([0, 1, 2, .. "needle"u8.ToArray()])); // binary: never searched
    }
}

public class ContentReaderTests : IDisposable
{
    private readonly string folder = Directory.CreateTempSubdirectory("se-content-").FullName;

    public void Dispose() => Directory.Delete(folder, true);

    private string Write(string name, byte[] bytes)
    {
        var path = Path.Combine(folder, name);
        File.WriteAllBytes(path, bytes);
        return path;
    }

    private static ContentMatch? Probe(ContentReader reader, string path, SearchFilterSet? filters = null)
    {
        var info = new FileInfo(path);
        return reader.Probe(path, info.Name, info.Length, info.LastWriteTimeUtc, info.Attributes, filters ?? SearchFilterSet.None, CancellationToken.None);
    }

    [Fact]
    public void ReadsATextFileAndSkipsABinaryOne()
    {
        var reader = ContentReader.Create("needle")!;
        Assert.Equal(1, Probe(reader, Write("a.txt", "some needle here"u8.ToArray()))!.Count);
        Assert.Null(Probe(reader, Write("b.dat", "some needle here"u8.ToArray()))); // binary extension
        Assert.Null(Probe(reader, Write("c.txt", [0, 0, .. "needle"u8.ToArray()]))); // NUL: binary by its bytes
    }

    [Fact]
    public void AFileOverTheLimitIsNotReadAndIsCounted()
    {
        var reader = ContentReader.Create("needle", new ContentSearchOptions(MaxFileBytes: 1000))!;
        Assert.Null(Probe(reader, Write("big.txt", [.. new byte[2000].Select(_ => (byte)'a'), .. "needle"u8.ToArray()])));
        Assert.Null(Probe(reader, Write("big2.txt", [.. new byte[1500].Select(_ => (byte)'a'), .. "needle"u8.ToArray()])));
        Assert.Equal(2, reader.Skipped.TooLarge);
        Assert.False(reader.Skipped.Limited);
        Assert.NotNull(Probe(reader, Write("ok.txt", "needle"u8.ToArray())));
    }

    [Fact]
    public void TheBudgetEndsTheReading()
    {
        var reader = ContentReader.Create("needle", new ContentSearchOptions(BudgetBytes: 100))!;
        var bytes = new byte[200];
        Array.Fill(bytes, (byte)'a');
        Assert.Null(Probe(reader, Write("first.txt", bytes)));      // read: 200 bytes, over the budget now
        Assert.Null(Probe(reader, Write("second.txt", "needle"u8.ToArray()))); // not opened any more
        Assert.True(reader.Skipped.Limited);
        Assert.True(reader.BytesRead >= 200);
    }

    [Fact]
    public void TheFiltersAreAskedBeforeTheFileIsOpened()
    {
        var reader = ContentReader.Create("needle")!;
        var path = Write("note.txt", "needle"u8.ToArray());
        Assert.Null(Probe(reader, path, new SearchFilterSet([new SearchFilter.OfKind(SearchKind.Image)])));
        Assert.Null(Probe(reader, path, new SearchFilterSet([new SearchFilter.OfSize(SizeComparison.LargerThan, 1, SizeUnit.Kilobytes)])));
        Assert.Equal(0, reader.BytesRead);
        Assert.NotNull(Probe(reader, path, new SearchFilterSet([new SearchFilter.OfKind(SearchKind.Document)])));
    }

    [Fact]
    public void AFileAnotherProgramHasOpenIsStillRead()
    {
        var path = Write("shared.txt", "needle"u8.ToArray());
        using var other = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.Read | FileShare.Write); // an editor
        var reader = ContentReader.Create("needle")!;
        Assert.NotNull(Probe(reader, path));
    }

    [Fact]
    public void NeverLocksTheFileItReads()
    {
        var path = Write("free.txt", "needle"u8.ToArray());
        var reader = ContentReader.Create("needle")!;
        Assert.NotNull(Probe(reader, path));
        File.WriteAllText(path, "changed"); // writable and deletable right after
        File.Delete(path);
    }

    [Fact]
    public void ALinkOrAPlaceholderIsNeverFollowed()
    {
        var path = Write("t.txt", "needle"u8.ToArray());
        var reader = ContentReader.Create("needle")!;
        var size = new FileInfo(path).Length;
        Assert.Null(reader.Probe(path, "t.txt", size, DateTime.UtcNow, FileAttributes.ReparsePoint, SearchFilterSet.None, CancellationToken.None));
        Assert.Null(reader.Probe(path, "t.txt", size, DateTime.UtcNow, (FileAttributes)0x400000, SearchFilterSet.None, CancellationToken.None)); // recall on data access
        Assert.Null(reader.Probe(path, "t.txt", size, DateTime.UtcNow, FileAttributes.Directory, SearchFilterSet.None, CancellationToken.None));
    }

    [Fact]
    public void ACancelledSearchLetsGoOfAFile()
    {
        var path = Write("c.txt", "needle"u8.ToArray());
        var reader = ContentReader.Create("needle")!;
        using var cancelled = new CancellationTokenSource();
        cancelled.Cancel();
        Assert.Null(reader.Probe(path, "c.txt", 6, DateTime.UtcNow, FileAttributes.Normal, SearchFilterSet.None, cancelled.Token));
    }

    [Fact]
    public void ReadsUtf16WithABomAndWindows1252()
    {
        var reader = ContentReader.Create("café")!;
        Assert.NotNull(Probe(reader, Write("u16.txt", [.. Encoding.Unicode.GetPreamble(), .. Encoding.Unicode.GetBytes("un café noir")])));
        Assert.NotNull(Probe(reader, Write("u8.txt", Encoding.UTF8.GetBytes("un café noir"))));
        Assert.NotNull(Probe(reader, Write("legacy.txt", [.. "un caf"u8.ToArray(), 0xE9, .. " noir"u8.ToArray()])));
    }
}
