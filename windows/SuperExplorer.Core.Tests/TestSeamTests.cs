using SuperExplorer.Core;

namespace SuperExplorer.Core.Tests;

public class TestSeamTests
{
    private static readonly Dictionary<string, string> Variables = new(StringComparer.OrdinalIgnoreCase)
    {
        ["SE_E2E"] = "1", ["SE_E2E_SOCKET"] = "pipe", ["SE_HOME"] = @"C:\fixture", ["SE_START_PATH"] = @"C:\fixture",
        ["SE_USER_DATA"] = @"C:\data", ["SE_APPEARANCE"] = "dark", ["SE_VOLUMES_DIR"] = @"C:\drives", ["se_trash_dir"] = @"C:\bin",
    };

    private static AppEnvironment Read(bool testSeams, Dictionary<string, string>? variables = null) =>
        AppEnvironment.From(AppEnvironment.Honoured(variables ?? Variables, testSeams), @"C:\Users\me", @"C:\Users\me\AppData\Local");

    [Fact]
    public void AReleaseBuildIgnoresEverySeVariable()
    {
        var environment = Read(testSeams: false);
        Assert.Equal(Read(testSeams: false, []), environment);
        Assert.False(environment.IsE2E);
        Assert.Null(environment.E2ESocketPath);
        Assert.Null(environment.RecycleBinDir);
        Assert.Null(environment.ClipboardFile);
        Assert.Equal(@"C:\Users\me", environment.Home);
    }

    [Fact]
    public void TestModeHasItsOwnRecycleBinAndClipboard()
    {
        var environment = Read(testSeams: true);
        Assert.Equal(@"C:\bin", environment.RecycleBinDir);
        Assert.Equal(@"C:\data\clipboard.json", environment.ClipboardFile);
        var plain = Read(testSeams: true, new() { ["SE_E2E"] = "1", ["SE_USER_DATA"] = @"C:\data" });
        Assert.Equal(@"C:\data\RecycleBin", plain.RecycleBinDir);
    }

    [Fact]
    public void TheDriverIsOnlyAskedForInTestMode()
    {
        Assert.Equal("pipe", Read(testSeams: true).E2ESocketPath);
        Assert.Null(Read(testSeams: true, new() { ["SE_E2E_SOCKET"] = "pipe" }).E2ESocketPath);
        Assert.Null(Read(testSeams: true, new() { ["SE_E2E"] = "0", ["SE_E2E_SOCKET"] = "pipe" }).E2ESocketPath);
    }

    [Fact]
    public void OutsideTestModeTheTrashVariableChangesNothing() =>
        Assert.Null(Read(testSeams: true, new() { ["SE_TRASH_DIR"] = @"C:\bin" }).RecycleBinDir);

    [Fact]
    public void AClipboardInAFileRoundTrips()
    {
        var folder = Path.Combine(Path.GetTempPath(), $"se-fixture-{Guid.NewGuid():N}");
        var path = Path.Combine(folder, "clipboard.json");
        try
        {
            var clipboard = new FileBackedClipboard(path);
            Assert.Null(clipboard.Read());
            clipboard.Write(new ClipboardFiles([@"C:\a.txt"], Cut: true));
            var read = new FileBackedClipboard(path).Read()!;
            Assert.Equal([@"C:\a.txt"], read.Paths);
            Assert.True(read.Cut);
            clipboard.Clear();
            Assert.Null(clipboard.Read());
        }
        finally
        {
            if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true);
        }
    }
}
