namespace SuperExplorer.Core.Tests;

public class OpenPathsTests
{
    private const string Cwd = @"C:\work";

    private static Func<string, PathKind> Disk(params string[] folders) =>
        path => path.EndsWith(".txt", StringComparison.OrdinalIgnoreCase) || path.EndsWith(".md", StringComparison.OrdinalIgnoreCase)
            ? PathKind.File
            : folders.Contains(path, PathUtil.Comparer) || PathUtil.IsRoot(path) ? PathKind.Folder : PathKind.Missing;

    private static IReadOnlyList<OpenTarget> Open(string[] args, Func<string, PathKind> disk) =>
        OpenPaths.Classify(OpenPaths.ParseArguments(args, Cwd), disk);

    [Fact]
    public void AFolderOpensItselfAndAFileItsFolderWithTheFileSelected()
    {
        var targets = Open([@"C:\a", @"C:\b\notes.txt"], Disk(@"C:\a", @"C:\b"));
        Assert.Equal([new OpenTarget(@"C:\a"), new OpenTarget(@"C:\b", @"C:\b\notes.txt")], targets);
    }

    [Fact]
    public void ExplorersSelectSwitchIsUnderstoodInBothSpellings()
    {
        var disk = Disk(@"C:\a b", @"C:\a b\sub");
        Assert.Equal([new OpenTarget(@"C:\a b", @"C:\a b\x.txt")], Open([@"/select,C:\a b\x.txt"], disk));
        Assert.Equal([new OpenTarget(@"C:\a b", @"C:\a b\x.txt")], Open(["/SELECT,", @"C:\a b\x.txt"], disk));
        // a folder asked for with /select, opens its parent with it selected; /e and /root just open the folder
        Assert.Equal([new OpenTarget(@"C:\a b", @"C:\a b\sub")], Open([@"/select,C:\a b\sub"], disk));
        Assert.Equal([new OpenTarget(@"C:\a b\sub")], Open([@"/e,C:\a b\sub"], disk));
        Assert.Equal([new OpenTarget(@"C:\a b\sub")], Open(["/root,", @"C:\a b\sub"], disk));
    }

    [Fact]
    public void ADriveRootWithSelectOpensItself() =>
        Assert.Equal([new OpenTarget(@"C:\")], Open([@"/select,C:\"], Disk()));

    [Fact]
    public void MissingPathsOtherSwitchesAndOurOwnOptionsAreSkipped()
    {
        var targets = Open(["--menu-host", "/n", "", "  ", @"C:\gone", "https://example.com/x", @"C:\a"], Disk(@"C:\a"));
        Assert.Equal([new OpenTarget(@"C:\a")], targets);
    }

    [Fact]
    public void RepeatsAreDroppedAndOneFolderIsOneTabWithTheSelection()
    {
        var disk = Disk(@"C:\a");
        Assert.Equal([new OpenTarget(@"C:\a")], Open([@"C:\a", @"c:\A\", @"C:\a\."], disk));
        // a file in a folder that was named first: still one tab, and the file is selected in it
        Assert.Equal([new OpenTarget(@"C:\a", @"C:\a\x.txt")], Open([@"C:\a", @"C:\a\x.txt"], disk));
    }

    [Fact]
    public void RelativePathsStartFromTheFolderTheLaunchWasMadeIn() =>
        Assert.Equal([new OpenTarget(@"C:\work\sub")], Open(["sub", @"..\work\sub"], Disk(@"C:\work\sub")));

    [Fact]
    public void FileUrlsAreFollowedButNotOtherUrls() =>
        Assert.Equal([new OpenTarget(@"C:\a b")], Open(["file:///C:/a%20b", "ftp://host/x"], Disk(@"C:\a b")));

    [Fact]
    public void AtMostThirtyTabsAreOpenedAndTwoHundredPathsLookedAt()
    {
        var folders = Enumerable.Range(0, 300).Select(i => $@"C:\f{i}").ToArray();
        var asked = 0;
        var disk = Disk(folders);
        var targets = OpenPaths.Classify(folders.Select(f => new OpenRequest(f)), p => { asked++; return disk(p); });
        Assert.Equal(OpenPaths.MaxOpen, targets.Count);
        Assert.Equal(folders[0], targets[0].Folder);
        Assert.Equal(OpenPaths.MaxProbed, asked);
    }

    [Fact]
    public void ANameEndingInADotOrSpaceKeepsItsSpelling()
    {
        var requests = OpenPaths.ParseArguments([@"C:\a\x.", @"C:\a\y "], Cwd);
        Assert.Equal([@"C:\a\x.", @"C:\a\y "], requests.Select(r => r.Path));
    }

    [Fact]
    public void TheQueueHoldsUntilReadyThenDeliversInOrderAndAfterwardsPassesThrough()
    {
        var queue = new OpenQueue<int>(limit: 3);
        queue.Add([1, 2]);
        queue.Add([3, 4]);
        Assert.Equal(3, queue.Held);
        var got = new List<int>();
        queue.Ready(items => got.AddRange(items));
        Assert.Equal([1, 2, 3], got);
        Assert.True(queue.IsReady);
        queue.Add([9]);
        Assert.Equal([1, 2, 3, 9], got);
        Assert.Equal(0, queue.Held);
    }

    [Fact]
    public void ReadyWithNothingHeldDeliversNothing()
    {
        var calls = 0;
        new OpenQueue<int>().Ready(_ => calls++);
        Assert.Equal(0, calls);
    }

    [Fact]
    public void AHandOverSurvivesTheWireAndHostileLinesAreRefused()
    {
        var message = new HandOver([@"C:\a b", "/select,", "é\"x"], @"C:\work");
        var line = message.Encode();
        Assert.DoesNotContain('\n', line);
        var back = HandOver.TryParse(line)!;
        Assert.Equal(message.Arguments, back.Arguments);
        Assert.Equal(@"C:\work", back.WorkingFolder);
        Assert.Null(HandOver.TryParse(""));
        Assert.Null(HandOver.TryParse("not json"));
        Assert.Null(HandOver.TryParse("{\"args\":[1]}"));
        Assert.Null(HandOver.TryParse("{\"args\":\"x\"}"));
        Assert.Null(HandOver.TryParse("{\"args\":[" + string.Join(',', Enumerable.Repeat("\"a\"", HandOver.MaxArguments + 1)) + "]}"));
    }

    [Fact]
    public void TheInstanceKeyIsPerUserDataFolder()
    {
        Assert.Equal(InstanceKey.For(@"C:\Data\X"), InstanceKey.For(@"c:\data\x\"));
        Assert.NotEqual(InstanceKey.For(@"C:\Data\X"), InstanceKey.For(@"C:\Data\Y"));
        Assert.Equal(16, InstanceKey.For(@"C:\Data\X").Length);
    }
}
