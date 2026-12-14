namespace SuperExplorer.Core.Tests;

public class FileNamingTests
{
    [Theory]
    [InlineData("CON", "CON")]
    [InlineData("nul", "NUL")]
    [InlineData("Com1.txt", "COM1")]
    [InlineData("LPT9.tar.gz", "LPT9")]
    [InlineData("aux .log", "AUX")]
    [InlineData("COM¹", "COM¹")]
    [InlineData("PRN", "PRN")]
    public void DeviceNamesAreRefused(string name, string device)
    {
        Assert.Equal(NameProblem.Reserved, FileNaming.Problem(name));
        Assert.Equal($"The name “{name}” can’t be used. Windows keeps “{device}” for a device.", FileNaming.Message(NameProblem.Reserved, name));
    }

    [Theory]
    [InlineData('\\')]
    [InlineData('/')]
    [InlineData(':')]
    [InlineData('*')]
    [InlineData('?')]
    [InlineData('"')]
    [InlineData('<')]
    [InlineData('>')]
    [InlineData('|')]
    public void ForbiddenCharactersAreRefused(char bad) => Assert.Equal(NameProblem.ForbiddenCharacter, FileNaming.Problem($"a{bad}b.txt"));

    [Theory]
    [InlineData("", NameProblem.Empty)]
    [InlineData("   ", NameProblem.Empty)]
    [InlineData(".", NameProblem.Dots)]
    [InlineData("..", NameProblem.Dots)]
    [InlineData("name.", NameProblem.TrailingDotOrSpace)]
    [InlineData("name ", NameProblem.TrailingDotOrSpace)]
    [InlineData("...", NameProblem.TrailingDotOrSpace)]
    [InlineData("a\tb", NameProblem.ControlCharacter)]
    public void OtherNamesWindowsWouldChangeAreRefused(string name, NameProblem problem)
    {
        Assert.Equal(problem, FileNaming.Problem(name));
        Assert.EndsWith(".", FileNaming.Message(problem, name).TrimEnd('|', ' ', '>', '<'));
    }

    [Theory]
    [InlineData("notes.txt")]
    [InlineData(".gitignore")]
    [InlineData(" leading space")]
    [InlineData("console.log")]
    [InlineData("COM10")]
    [InlineData("nullable.cs")]
    [InlineData("Résumé (2) [final] #1.pdf")]
    public void OrdinaryNamesPass(string name) => Assert.Null(FileNaming.Problem(name));

    [Fact]
    public void ANameHas255CharactersAtMost()
    {
        Assert.Null(FileNaming.Problem(new string('a', 255)));
        Assert.Equal(NameProblem.TooLong, FileNaming.Problem(new string('a', 256)));
    }
}

public class ForApiTests
{
    [Fact]
    public void AShortPathIsLeftAloneAndALongOneIsPrefixed()
    {
        Assert.Equal(@"C:\a\b", PathUtil.ForApi(@"C:\a\b"));
        var deep = @"C:\" + new string('a', 300);
        Assert.Equal(@"\\?\" + deep, PathUtil.ForApi(deep));
        Assert.Equal(deep, PathUtil.Normalize(PathUtil.ForApi(deep))); // and normalises back
        Assert.Equal(@"\\?\UNC\server\share\" + new string('b', 300), PathUtil.ForApi(@"\\server\share\" + new string('b', 300)));
    }

    [Theory]
    [InlineData(@"C:\t\ends with dot.")]
    [InlineData(@"C:\t\ends with space ")]
    [InlineData(@"C:\t\aux.c")]
    [InlineData(@"C:\t\nul\file")]
    public void NamesWin32WouldRewriteArePrefixed(string path) => Assert.Equal(@"\\?\" + path, PathUtil.ForApi(path));
}

public class LinkTests
{
    private const uint SymLink = 0xA000000C, Junction = 0xA0000003, CloudPlaceholder = 0x9000001A;

    [Fact]
    public void OnlyShortcutsSymbolicLinksAndJunctionsAreLinks()
    {
        Assert.Equal(LinkKind.Junction, LinkKinds.Of("j", true, FileAttributes.Directory | FileAttributes.ReparsePoint, Junction));
        Assert.Equal(LinkKind.SymbolicLink, LinkKinds.Of("s", false, FileAttributes.ReparsePoint, SymLink));
        Assert.Equal(LinkKind.Shortcut, LinkKinds.Of("Photos.LNK", false, FileAttributes.Archive, 0));
        Assert.Equal(LinkKind.None, LinkKinds.Of("folder.lnk", true, FileAttributes.Directory, 0));
        Assert.Equal(LinkKind.None, LinkKinds.Of("cloud.docx", false, FileAttributes.ReparsePoint, CloudPlaceholder));
    }

    [Fact]
    public void AFolderLinkStandsAsItsFolderABrokenOneIsNamedAndAFileLinkOpensItself()
    {
        static FileEntry Entry(string name, LinkKind link) => new() { Path = @"C:\t\" + name, Name = name, Link = link };
        var selection = new[]
        {
            Entry("Photos.lnk", LinkKind.Shortcut), Entry("gone.lnk", LinkKind.Shortcut),
            Entry("tool.lnk", LinkKind.Shortcut), Entry("plain.txt", LinkKind.None),
        };
        var plan = LinkPlan.For(selection, e => e.Name switch
        {
            "Photos.lnk" => new LinkTarget(LinkTargetKind.Folder, @"D:\Photos"),
            "gone.lnk" => new LinkTarget(LinkTargetKind.Broken),
            "tool.lnk" => new LinkTarget(LinkTargetKind.Shell),
            _ => throw new InvalidOperationException("only links are resolved"),
        });
        Assert.Equal(["gone.lnk"], plan.Broken);
        Assert.Equal([@"D:\Photos", @"C:\t\tool.lnk", @"C:\t\plain.txt"], plan.Entries.Select(e => e.Path));
        Assert.True(plan.Entries[0].IsDirectory);
        Assert.Equal(@"D:\Photos", OpenPlan.For([plan.Entries[0]]).Enter);
    }
}
