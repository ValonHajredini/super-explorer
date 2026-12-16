using System.Reflection;

namespace SuperExplorer.Core.Tests;

public class AppInfoTests
{
    [Fact]
    public void TheNameIsSuperExplorer() => Assert.Equal("Super Explorer", AppInfo.Name);

    [Theory]
    [InlineData("0.9.1 (212)", "0.9.1", 212)]
    [InlineData("0.9.1 (0)", "0.9.1", 0)]
    [InlineData("1.2.3", "1.2.3", 0)]
    [InlineData("  2.0.0 (7) ", "2.0.0", 7)]
    [InlineData("1.0.0 (abc)", "1.0.0 (abc)", 0)]
    [InlineData("", "0.0.0", 0)]
    [InlineData(null, "0.0.0", 0)]
    public void ReadsVersionAndBuildFromTheStamp(string? stamp, string version, int build) =>
        Assert.Equal((version, build), AppInfo.ParseInformationalVersion(stamp));

    [Fact]
    public void TheVersionLineReadsLikeTheMacs() => Assert.Equal("Version 0.9.1 (212)", AppInfo.VersionLine("0.9.1", 212));

    /// <summary>The build stamps the repo's VERSION file into every assembly: Core's own stamp must be that version.</summary>
    [Fact]
    public void TheBuildStampsTheRepoVersionFile()
    {
        var versionFile = FindUp("VERSION");
        Assert.NotNull(versionFile);
        var expected = File.ReadAllText(versionFile!).Trim();
        var (version, _) = AppInfo.VersionOf(typeof(AppInfo).Assembly);
        Assert.Equal(expected, version);
        Assert.Equal(expected + ".0", typeof(AppInfo).Assembly.GetName().Version!.ToString());
    }

    private static string? FindUp(string name)
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir != null; dir = dir.Parent)
        {
            // the repo root is the folder that holds both VERSION and the windows folder
            var candidate = Path.Combine(dir.FullName, name);
            if (File.Exists(candidate) && Directory.Exists(Path.Combine(dir.FullName, "windows"))) return candidate;
        }
        return null;
    }
}
