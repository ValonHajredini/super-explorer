namespace SuperExplorer.Core.Tests;

public class AboutInfoTests
{
    [Fact]
    public void ReadsTheStampLikeTheMacsAboutPanel()
    {
        var about = AboutInfo.From("0.9.1 (212)", "Copyright © 2026 Super Explorer");
        Assert.Equal("Super Explorer", about.Name);
        Assert.Equal("0.9.1", about.Version);
        Assert.Equal(212, about.Build);
        Assert.Equal("Version 0.9.1 (212)", about.VersionLine);
        Assert.Equal("Copyright © 2026 Super Explorer", about.Copyright);
    }

    [Fact]
    public void ALicenceLineAndALinkToTheRepositoryLicence()
    {
        var about = AboutInfo.From("1.0.0 (1)");
        Assert.Contains("MIT", about.Licence);
        Assert.Contains("name and the icon", about.Licence);
        Assert.StartsWith("https://github.com/", about.LicenceUrl);
        Assert.EndsWith("/LICENSE", about.LicenceUrl);
    }

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    public void AnUnstampedBuildStillHasAnAbout(string? stamp)
    {
        var about = AboutInfo.From(stamp, null);
        Assert.Equal("Version 0.0.0 (0)", about.VersionLine);
        Assert.Equal("Copyright © 2026 Super Explorer", about.Copyright);
    }

    /// <summary>What the About window shows IS what the build stamped: the repo's VERSION file.</summary>
    [Fact]
    public void TheAboutOfThisAssemblyIsTheVersionFile()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir != null; dir = dir.Parent)
        {
            var file = Path.Combine(dir.FullName, "VERSION");
            if (!File.Exists(file) || !Directory.Exists(Path.Combine(dir.FullName, "windows"))) continue;
            Assert.Equal(File.ReadAllText(file).Trim(), AboutInfo.Of(typeof(AppInfo).Assembly).Version);
            return;
        }
        Assert.Fail("VERSION not found");
    }
}
