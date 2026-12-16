using System.Diagnostics;
using Xunit;

namespace SuperExplorer.Core.Tests;

public class HtmlPreviewTests
{
    private static string Url(string path) => HtmlPreview.Origin + HtmlPreview.UrlPath(path);

    [Theory]
    [InlineData("html", true)]
    [InlineData(".HTM", true)]
    [InlineData("xhtml", true)]
    [InlineData("txt", false)]
    [InlineData("svg", false)]
    [InlineData("", false)]
    public void WhichFilesArePages(string extension, bool page) => Assert.Equal(page, HtmlPreview.IsPage(extension));

    [Fact]
    public void TheAddressIsThePathOfThePage()
    {
        Assert.Equal("/C:/a%20b/c.html", HtmlPreview.UrlPath(@"C:\a b\c.html"));
        Assert.Equal("/unc/srv/share/x.html", HtmlPreview.UrlPath(@"\\srv\share\x.html"));
        Assert.StartsWith("https://se-preview.invalid/C:/x/p.html?v=", HtmlPreview.DocumentUrl(@"C:\x\p.html", DateTime.UtcNow));
        Assert.Equal("https://se-preview.invalid/C:/x/p.html", HtmlPreview.DocumentUrl(@"C:\x\p.html", null));
    }

    [Fact]
    public void ThePolicyKeepsTheNetworkAndTheOriginShut()
    {
        var csp = HtmlPreview.ContentSecurityPolicy;
        Assert.Contains("connect-src 'none'", csp);
        Assert.Contains("default-src 'none'", csp);
        Assert.Contains("frame-src 'none'", csp);
        Assert.Contains("form-action 'none'", csp);
        Assert.Contains("base-uri 'none'", csp);
        Assert.Contains("sandbox allow-scripts", csp);
        Assert.DoesNotContain("allow-same-origin", csp); // an origin of its own: never the page's host
        Assert.DoesNotContain("http:", csp.Replace("https://se-preview.invalid", ""));
        Assert.DoesNotContain("*", csp);
    }

    [Fact]
    public void TheProxyIsABlackHoleAndLoopbackIsNotExempt()
    {
        var all = HtmlPreview.BrowserArguments(HtmlWall.None, 4567);
        Assert.Contains("--proxy-server=socks5://127.0.0.1:4567", all);
        Assert.Contains("--proxy-bypass-list=<-loopback>", all);
        Assert.Contains("--force-webrtc-ip-handling-policy=disable_non_proxied_udp", all);
        var noProxy = HtmlPreview.BrowserArguments(HtmlWall.Proxy, 4567);
        Assert.DoesNotContain("--proxy-server", noProxy);
        Assert.Contains("disable_non_proxied_udp", noProxy);
        Assert.DoesNotContain("disable_non_proxied_udp", HtmlPreview.BrowserArguments(HtmlWall.Lockdown, 1));
    }

    [Fact]
    public void WallsAreParsedFromTheTestVariable()
    {
        Assert.Equal(HtmlWall.None, HtmlWalls.Parse(null));
        Assert.Equal(HtmlWall.Csp | HtmlWall.Rules, HtmlWalls.Parse("csp, RULES"));
        Assert.Equal(HtmlWall.Proxy, HtmlWalls.Parse("proxy,nonsense"));
        Assert.Equal(HtmlWall.None, HtmlWalls.Parse("none"));
    }

    [Fact]
    public void TheGuardScriptIsBuiltFromTheWallsThatAreUp()
    {
        var full = HtmlPreview.GuardScript(lockdown: true, input: true);
        Assert.Contains("RTCPeerConnection", full);
        Assert.Contains("isTrusted", full);
        Assert.Contains("speak", full);
        Assert.DoesNotContain("RTCPeerConnection", HtmlPreview.GuardScript(lockdown: false, input: true));
        Assert.DoesNotContain("isTrusted", HtmlPreview.GuardScript(lockdown: true, input: false));
    }

    [Fact]
    public void OnlyTheDocumentItselfIsEverNavigatedTo()
    {
        var document = "https://se-preview.invalid/C:/x/p.html?v=1";
        var guard = new HtmlNavigationGuard(document);
        Assert.False(guard.Allow("https://evil.example/", true));
        Assert.True(guard.Allow(document, true));
        Assert.False(guard.Allow(document, true)); // a reload by script is a second navigation
        Assert.False(guard.Allow("mailto:a@b.c", true));
        Assert.False(guard.Allow(document, false)); // a frame
        guard.PopupBlocked();
        Assert.Equal(1, guard.Allowed);
        Assert.Equal(4, guard.Blocked.Count);
        Assert.Equal(1, guard.PopupsBlocked);
    }

    [Fact]
    public void TheBudgetStopsAScriptThatAsksForEver()
    {
        var budget = new HtmlShowingBudget();
        for (var i = 0; i < HtmlPreview.MaxFilesPerShowing; i++) Assert.True(budget.TryTake(1));
        Assert.False(budget.TryTake(1));
        var bytes = new HtmlShowingBudget();
        Assert.True(bytes.TryTake(HtmlPreview.MaxBytesPerShowing - 10));
        Assert.False(bytes.TryTake(11));
        Assert.True(bytes.TryTake(10));
    }
}

public class HtmlResourceResolverTests : IDisposable
{
    private readonly Scratch scratch = new();
    private readonly string page;

    public HtmlResourceResolverTests()
    {
        page = scratch.File("site/index.html", "<html></html>");
        scratch.File("site/style.css", "p{}");
        scratch.File("site/img/pic.png", "png");
        scratch.File("site/notes.txt", "txt");
        scratch.File("secret/passwords.css", "secret");
    }

    public void Dispose() => scratch.Dispose();

    private HtmlResolution Ask(string relative) => HtmlResourceResolver.Resolve(page, Url(PathUtil.Parent(page)) + "/" + relative);
    private static string Url(string path) => HtmlPreview.Origin + HtmlPreview.UrlPath(path);

    [Fact]
    public void TheDocumentAndFilesBelowItAreServed()
    {
        var document = HtmlResourceResolver.Resolve(page, HtmlPreview.DocumentUrl(page, DateTime.UtcNow));
        Assert.Equal(HtmlResolutionKind.Document, document.Kind);
        Assert.Equal("text/html", document.ContentType);
        Assert.Equal(200, document.Status);
        Assert.Equal(HtmlResolutionKind.Resource, Ask("style.css").Kind);
        Assert.Equal("text/css", Ask("style.css").ContentType);
        Assert.Equal("image/png", Ask("img/pic.png").ContentType);
        Assert.Equal(HtmlResolutionKind.Resource, Ask("IMG/PIC.PNG").Kind); // Windows names ignore case
    }

    [Theory]
    [InlineData("../secret/passwords.css")]
    [InlineData("%2E%2E/secret/passwords.css")]
    [InlineData("img/%2e%2e/%2e%2e/secret/passwords.css")]
    [InlineData("..%5Csecret%5Cpasswords.css")]
    [InlineData("img%5C..%5C..%5Csecret%5Cpasswords.css")]
    [InlineData("C:/Windows/win.ini")]
    [InlineData("style.css:stream")]
    [InlineData("style.css%3A%3A%24DATA")]
    [InlineData("CON.css")]
    [InlineData("nul")]
    [InlineData("style.css.")]
    [InlineData("style.css%20")]
    [InlineData("a%00.css")]
    [InlineData("")]
    public void AnythingThatClimbsOrNamesSomethingElseIsRefused(string relative) =>
        Assert.Equal(HtmlResolutionKind.Forbidden, Ask(relative).Kind);

    [Fact]
    public void OnlyTheKindsAPageNeedsAreServed()
    {
        Assert.Equal(HtmlResolutionKind.Forbidden, Ask("notes.txt").Kind);
        scratch.File("site/other.html", "<p>");
        Assert.Equal(HtmlResolutionKind.Forbidden, Ask("other.html").Kind); // no frames
        scratch.File("site/run.exe", "MZ");
        Assert.Equal(HtmlResolutionKind.Forbidden, Ask("run.exe").Kind);
    }

    [Fact]
    public void AnotherHostOrSchemeOrFolderIsRefused()
    {
        Assert.Equal(HtmlResolutionKind.Forbidden, HtmlResolver("https://evil.example/C:/x/style.css").Kind);
        Assert.Equal(HtmlResolutionKind.Forbidden, HtmlResolver("http://se-preview.invalid/" + "C:/x").Kind);
        Assert.Equal(HtmlResolutionKind.Forbidden, HtmlResolver("file:///C:/Windows/win.ini").Kind);
        Assert.Equal(HtmlResolutionKind.Forbidden, HtmlResolver(Url(scratch.At("secret/passwords.css"))).Kind); // a sibling folder
        Assert.Equal(HtmlResolutionKind.Forbidden, HtmlResolver(Url(PathUtil.Parent(PathUtil.Parent(page))) + "/site/../secret/passwords.css").Kind); // reached from above
        Assert.Equal(HtmlResolutionKind.Forbidden, HtmlResolver("https://se-preview.invalid:8443/x").Kind);
    }

    private HtmlResolution HtmlResolver(string url) => HtmlResourceResolver.Resolve(page, url);

    [Fact]
    public void ANameThatIsNotThereIsNotFound()
    {
        Assert.Equal(HtmlResolutionKind.NotFound, Ask("missing.css").Kind);
        Assert.Equal(HtmlResolutionKind.NotFound, Ask("img.css").Kind);
        scratch.File("site/dir.css/x.txt");
        Assert.Equal(HtmlResolutionKind.NotFound, Ask("dir.css").Kind); // a folder named like a style sheet
    }

    [Fact]
    public void ALinkThatLeadsOutOfTheFolderIsRefusedWhereverItPoints()
    {
        var link = scratch.At("site/linked");
        var made = Process.Start(new ProcessStartInfo("cmd.exe") { UseShellExecute = false, CreateNoWindow = true, ArgumentList = { "/c", "mklink", "/J", link, scratch.At("secret") } })!;
        made.WaitForExit();
        Assert.True(Directory.Exists(link), "the junction could not be made");
        Assert.Equal(HtmlResolutionKind.Forbidden, Ask("linked/passwords.css").Kind);
        // and the real thing, which is the same file, is not reachable from the page's address either
        Assert.Equal(HtmlResolutionKind.Forbidden, HtmlResolver(Url(scratch.At("secret/passwords.css"))).Kind);
        Directory.Delete(link); // the link only, never what it points at
        Assert.True(File.Exists(scratch.At("secret/passwords.css")));
    }

    [Fact]
    public void ABigFileIsNotServed()
    {
        using (var stream = File.Create(scratch.At("site/big.css"))) stream.SetLength(HtmlPreview.MaxResourceBytes + 1);
        Assert.Equal(HtmlResolutionKind.TooLarge, Ask("big.css").Kind);
        Assert.Equal(413, Ask("big.css").Status);
        using (var stream = File.Create(scratch.At("site/big.html"))) stream.SetLength(HtmlPreview.MaxDocumentBytes + 1);
        Assert.Equal(HtmlResolutionKind.TooLarge, HtmlResourceResolver.Resolve(scratch.At("site/big.html"), HtmlPreview.DocumentUrl(scratch.At("site/big.html"), null)).Kind);
    }

    [Fact]
    public void WithTheFolderWallDownAFileOutsideIsServed_SoATestCanProveTheOthers()
    {
        var outside = HtmlResourceResolver.Resolve(page, Url(scratch.At("secret/passwords.css")), folderWall: false);
        Assert.Equal(HtmlResolutionKind.Resource, outside.Kind);
    }
}

public class ZipTreeTests
{
    private static IReadOnlyList<ZipEntry> Entries(byte[] zip)
    {
        using var stream = new MemoryStream(zip);
        return ZipReader.ReadAll(stream);
    }

    [Fact]
    public void FoldersAreRowsEvenWhenTheyAreOnlyImplied()
    {
        var zip = new ZipFixture().File("a/b/c.txt", "12345").File("a/d.txt", "1").File("top.txt", "123").Folder("empty").Build();
        var tree = ZipTree.Build(Entries(zip));
        Assert.Equal(["a", "empty", "top.txt"], tree.Roots.Select(r => r.Name)); // folders first
        Assert.Equal(["b", "d.txt"], tree.Roots[0].Children.Select(r => r.Name));
        Assert.Equal(6, tree.ItemCount); // a, b, c.txt, d.txt, empty, top.txt
        Assert.Equal(3, tree.Files);
        Assert.Equal(3, tree.Folders);
        Assert.Equal(9ul, tree.TotalSize);
        Assert.Equal(5ul, tree.Roots[0].Children[0].Children[0].Size);
        Assert.Equal("a/b/c.txt", tree.Roots[0].Children[0].Children[0].Path);
        Assert.False(tree.IsCut);
    }

    [Fact]
    public void NamesSortTheWayTheListDoes()
    {
        var zip = new ZipFixture().File("file10.txt").File("file2.txt").File("File1.txt").Build();
        Assert.Equal(["File1.txt", "file2.txt", "file10.txt"], ZipTree.Build(Entries(zip)).Roots.Select(r => r.Name));
    }

    [Fact]
    public void MacMetadataIsNeitherShownNorCounted()
    {
        var zip = new ZipFixture().File("a.txt").File("__MACOSX/._a.txt").File("__MACOSX/x/y").File("dir/._b.txt").File("dir/b.txt").Build();
        var tree = ZipTree.Build(Entries(zip));
        Assert.Equal(["dir", "a.txt"], tree.Roots.Select(r => r.Name));
        Assert.Equal(3, tree.ItemCount);
    }

    [Fact]
    public void MoreThanTheCapIsSaidInWordsAndHasNoTotal()
    {
        var zip = new ZipFixture();
        for (var i = 0; i < 25; i++) zip.File($"f{i:00}.txt", "ab");
        var tree = ZipTree.Build(Entries(zip.Build()), cap: 10);
        Assert.Equal(10, tree.ItemCount);
        Assert.Equal(15, tree.More);
        Assert.True(tree.IsCut);
        Assert.Null(tree.TotalSize);
        Assert.Equal("10 items · and 15 more", ZipPreviewText.Count(tree));
        Assert.DoesNotContain("·", ZipPreviewText.Totals(tree).Replace("files · ", ""), StringComparison.Ordinal);
    }

    [Fact]
    public void TheDefaultCapIs10000()
    {
        Assert.Equal(10_000, ZipTree.EntryCap);
        var zip = new ZipFixture();
        for (var i = 0; i < 10_050; i++) zip.File($"d/{i}.txt", "");
        var tree = ZipTree.Build(Entries(zip.Build()));
        Assert.Equal(10_000, tree.Files);
        Assert.Equal(50, tree.More);
    }

    [Fact]
    public void AVeryDeepPathEndsInOneRow()
    {
        var deep = string.Join('/', Enumerable.Range(0, 60).Select(i => "d" + i)) + "/leaf.txt";
        var tree = ZipTree.Build(Entries(new ZipFixture().File(deep, "x").Build()));
        var depth = 0;
        for (var node = tree.Roots[0]; ; node = node.Children[0]) { depth++; if (node.Children.Count == 0) break; }
        Assert.Equal(ZipTree.DepthLimit, depth);
        Assert.EndsWith("leaf.txt", tree.Flatten().Last().Name);
    }

    [Fact]
    public void TheTotalSaturatesWhenAnArchiveClaimsTooMuch()
    {
        var entries = new List<ZipEntry>
        {
            new() { Name = "a", Size = ulong.MaxValue - 1 }, new() { Name = "b", Size = 5 },
        };
        Assert.Equal(ulong.MaxValue, ZipTree.Build(entries).TotalSize);
    }

    [Fact]
    public void ABackslashNameAndAFileUsedAsAFolderDoNotBreakTheTree()
    {
        var entries = new List<ZipEntry> { new() { Name = @"win\dir\x.txt", Size = 1 }, new() { Name = "same", Size = 2 }, new() { Name = "same/inner.txt", Size = 3 } };
        var tree = ZipTree.Build(entries);
        Assert.Equal(["same", "win"], tree.Roots.Select(r => r.Name));
        Assert.True(tree.Roots[0].IsFolder);
    }

    [Fact]
    public void WordsForAFileThatIsNotAZip()
    {
        Assert.Equal("This archive can’t be shown. It may be damaged or not a ZIP.", ZipPreviewText.Message(new ZipException(ZipErrorKind.NotAZip)));
        var ex = Assert.Throws<ZipException>(() => ZipReader.ReadAll(new MemoryStream(new byte[100])));
        Assert.Equal(ZipErrorKind.NotAZip, ex.Kind);
    }
}
