using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_21 · Help ▸ About Super Explorer. The version it shows is the one the build stamped from the VERSION file.</summary>
public class W21_AboutTests
{
    private static string RepoVersion()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir != null; dir = dir.Parent)
        {
            var file = Path.Combine(dir.FullName, "VERSION");
            if (File.Exists(file) && Directory.Exists(Path.Combine(dir.FullName, "windows"))) return File.ReadAllText(file).Trim();
        }
        throw new InvalidOperationException("VERSION not found");
    }

    [Fact]
    public async Task HelpAboutShowsNameVersionBuildAndTheLicence()
    {
        using var fixture = Fixture.Make(new Dictionary<string, Fixture.Item> { ["Photos/beach.txt"] = "sand" });
        await SuperExplorerApp.WithAppAsync(fixture.At("Photos"), async app =>
        {
            Assert.False((await app.StateAsync()).Feature("about").GetProperty("open").GetBoolean());
            Assert.True((await app.MenuAsync(["Help", "About Super Explorer"])).Performed);
            var state = await app.WaitUntilStateAsync("About is open", s => s.Feature("about").GetProperty("windowHandle").GetInt64() != 0);
            var about = state.Feature("about");
            var version = RepoVersion();
            Assert.Equal(version, about.GetProperty("version").GetString());
            Assert.Matches(@"^Version " + System.Text.RegularExpressions.Regex.Escape(version) + @" \(\d+\)$", about.GetProperty("versionLine").GetString()!);
            Assert.Contains("MIT", about.GetProperty("licence").GetString());

            app.UseWindowHandle(about.GetProperty("windowHandle").GetInt64());
            var elements = await app.WaitUntilAsync("About shows its lines", els => els.WithId("about.version") != null && els.WithId("about.licence-link") != null);
            Assert.Equal("Super Explorer", elements.Text("about.name"));
            Assert.Equal(about.GetProperty("versionLine").GetString(), elements.Text("about.version"));
            Assert.Contains("MIT", elements.Text("about.licence"));
            Assert.Contains("Copyright", elements.Text("about.copyright"));
            Assert.NotNull(elements.WithId("about.licence-link"));
            app.Screenshot("w_21-about");
            await app.SendAsync("about.e2e-close");
        });
    }
}
