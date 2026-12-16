namespace SuperExplorer.Core.Tests;

public class PreferencesTests
{
    [Fact]
    public void DefaultsAreTheBehaviourBeforeTheSettingsExisted()
    {
        foreach (var json in new string?[] { null, "", "   ", "not json", "[]", "{}", "42" })
        {
            var p = AppPreferences.FromJson(json);
            Assert.Equal(NewWindowFolder.Current, p.NewWindows);
            Assert.Null(p.Folder);
            Assert.Null(p.DefaultView);
            Assert.False(p.ShowHidden);
            Assert.True(p.ShowExtensions);
            Assert.Empty(p.HiddenSections);
        }
    }

    [Fact]
    public void ARoundTripKeepsEverything()
    {
        var p = new AppPreferences
        {
            NewWindows = NewWindowFolder.Folder, Folder = @"C:\Work", DefaultView = "icons", ShowHidden = true,
            ShowExtensions = false, HiddenSections = ["sidebar.network", "sidebar.cloud"],
        };
        var back = AppPreferences.FromJson(p.ToJson());
        Assert.Equal(NewWindowFolder.Folder, back.NewWindows);
        Assert.Equal(@"C:\Work", back.Folder);
        Assert.Equal("icons", back.DefaultView);
        Assert.True(back.ShowHidden);
        Assert.False(back.ShowExtensions);
        Assert.Equal(["sidebar.cloud", "sidebar.network"], back.HiddenSections);
    }

    [Fact]
    public void AFieldThatCannotBeReadIsItsDefaultAndTheRestSurvives()
    {
        var p = AppPreferences.FromJson("""{"newWindows":7,"showHidden":"yes","showExtensions":false,"defaultView":"list","hiddenSections":"x"}""");
        Assert.Equal(NewWindowFolder.Current, p.NewWindows);
        Assert.False(p.ShowHidden);
        Assert.False(p.ShowExtensions);
        Assert.Equal("list", p.DefaultView);
        Assert.Empty(p.HiddenSections);
        Assert.Equal(NewWindowFolder.Home, AppPreferences.FromJson("""{"newWindows":"HOME"}""").NewWindows);
        Assert.Equal(NewWindowFolder.Current, AppPreferences.FromJson("""{"newWindows":"nowhere"}""").NewWindows);
    }

    [Fact]
    public void SectionsComeAndGo()
    {
        var p = new AppPreferences().WithSection("a", false).WithSection("b", false).WithSection("a", false);
        Assert.False(p.ShowsSection("a"));
        Assert.True(p.ShowsSection("c"));
        Assert.Equal(["a", "b"], p.HiddenSections);
        Assert.True(p.WithSection("a", true).ShowsSection("a"));
    }

    [Fact]
    public void NewWindowsOpenWhereTheSettingSays()
    {
        Func<string, bool> there = _ => true, gone = _ => false;
        var current = new AppPreferences();
        Assert.Equal((@"C:\Here", null), NewWindowRules.Resolve(current, @"C:\Here", @"C:\Home", there));
        var home = current with { NewWindows = NewWindowFolder.Home };
        Assert.Equal((@"C:\Home", null), NewWindowRules.Resolve(home, @"C:\Here", @"C:\Home", gone));
        var chosen = current with { NewWindows = NewWindowFolder.Folder, Folder = @"C:\Work" };
        Assert.Equal((@"C:\Work", null), NewWindowRules.Resolve(chosen, @"C:\Here", @"C:\Home", there));
        var missing = NewWindowRules.Resolve(chosen, @"C:\Here", @"C:\Home", gone);
        Assert.Equal(@"C:\Here", missing.Path);
        Assert.Equal(NewWindowRules.GoneNotice, missing.Notice);
        // a folder never chosen is the current one, without a notice
        Assert.Equal((@"C:\Here", null), NewWindowRules.Resolve(chosen with { Folder = null }, @"C:\Here", @"C:\Home", gone));
    }

    [Theory]
    [InlineData("report.pdf", false, false, "report")]
    [InlineData("report.pdf", false, true, "report.pdf")]
    [InlineData("a.tar.gz", false, false, "a.tar")]
    [InlineData(".gitignore", false, false, ".gitignore")]
    [InlineData("README", false, false, "README")]
    [InlineData("name.", false, false, "name.")]
    [InlineData("v1.2", true, false, "v1.2")]
    public void ExtensionsHideOnlyWhereTheyAreOne(string name, bool dir, bool show, string expected) =>
        Assert.Equal(expected, NameDisplay.Shown(name, dir, show));

    [Fact]
    public void TheStartupStandInIsAFile()
    {
        var file = Path.Combine(Path.GetTempPath(), "se-startup-" + Guid.NewGuid().ToString("N"), "s.json");
        try
        {
            var startup = new FileStartupRegistration(file);
            Assert.False(startup.IsEnabled());
            Assert.Null(startup.Set(true, "\"C:\\x\\SuperExplorer.exe\""));
            Assert.True(startup.IsEnabled());
            Assert.Equal("\"C:\\x\\SuperExplorer.exe\"", startup.Read());
            Assert.Null(startup.Set(false, ""));
            Assert.False(startup.IsEnabled());
            Assert.Null(startup.Set(false, "")); // off again is not an error
        }
        finally { try { Directory.Delete(Path.GetDirectoryName(file)!, true); } catch (IOException) { } }
    }
}
