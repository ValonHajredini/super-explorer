namespace SuperExplorer.Core.Tests;

public class AppEnvironmentTests
{
    private const string RealHome = @"C:\Users\real";
    private const string LocalAppData = @"C:\Users\real\AppData\Local";

    private static AppEnvironment Env(params (string, string)[] variables) =>
        AppEnvironment.From(variables.ToDictionary(v => v.Item1, v => v.Item2), RealHome, LocalAppData);

    [Fact]
    public void WithNothingSetTheAppStartsAtHome()
    {
        var plain = Env();
        Assert.Equal(RealHome, plain.Home);
        Assert.Equal(plain.Home, plain.StartPath);
        Assert.False(plain.HomeIsOverridden);
        Assert.Equal(@"C:\Users\real\AppData\Local\Super Explorer", plain.UserData);
        Assert.Null(plain.Appearance);
        Assert.False(plain.IsE2E);
        Assert.Null(plain.E2ESocketPath);
        Assert.Null(plain.VolumesDir);
    }

    [Fact]
    public void TheVariablesOfTheMacApp()
    {
        var env = Env(
            ("SE_START_PATH", @"C:\Temp\x\"), ("SE_HOME", @"C:\Temp\home"), ("SE_USER_DATA", @"c:\Temp\ud"),
            ("SE_APPEARANCE", "Dark"), ("SE_E2E", "1"), ("SE_E2E_SOCKET", "se-pipe"), ("SE_VOLUMES_DIR", @"C:\Temp\drives"));
        Assert.Equal(@"C:\Temp\x", env.StartPath);
        Assert.Equal(@"C:\Temp\home", env.Home);
        Assert.True(env.HomeIsOverridden);
        Assert.Equal(@"C:\Temp\ud", env.UserData);
        Assert.Equal(Appearance.Dark, env.Appearance);
        Assert.True(env.IsE2E);
        Assert.Equal("se-pipe", env.E2ESocketPath);
        Assert.Equal(@"C:\Temp\drives", env.VolumesDir);
    }

    [Fact]
    public void HomeIsAlsoWhereTheAppStartsUnlessAStartPathIsGiven()
    {
        Assert.Equal(@"C:\Temp\home", Env(("SE_HOME", @"C:\Temp\home")).StartPath);
        Assert.Equal(RealHome, Env(("SE_START_PATH", "")).StartPath); // an empty variable is no variable
    }

    [Fact]
    public void AnUnknownAppearanceFollowsWindows()
    {
        Assert.Null(Env(("SE_APPEARANCE", "sepia")).Appearance);
        Assert.Equal(Appearance.Light, Env(("SE_APPEARANCE", "light")).Appearance);
    }

    [Fact]
    public void TheDrivesFolderIsATestOnlySeam()
    {
        // outside e2e the variable is ignored: a stray export must never hide a real user's drives
        Assert.Null(Env(("SE_VOLUMES_DIR", @"C:\Temp\drives")).VolumesDir);
        Assert.False(Env(("SE_E2E", "true")).IsE2E); // only "1" switches test mode on
    }
}

public class FavoritesTests
{
    [Fact]
    public void HomeDesktopDocumentsDownloads()
    {
        var favorites = FavoriteSpec.Defaults(@"C:\Temp\fix-home\");
        Assert.Equal(["fix-home", "Desktop", "Documents", "Downloads"], favorites.Select(f => f.Title));
        Assert.Equal(["home", "desktop", "documents", "downloads"], favorites.Select(f => f.Id));
        Assert.Equal(@"C:\Temp\fix-home", favorites[0].Path);
        Assert.Equal(@"C:\Temp\fix-home\Documents", favorites[2].Path);
    }

    [Fact]
    public void AFolderTheUserMovedIsUsedWhereItIs()
    {
        var favorites = FavoriteSpec.Defaults(@"C:\Users\me", documents: @"D:\OneDrive\Documents\");
        Assert.Equal(@"C:\Users\me\Desktop", favorites[1].Path);
        Assert.Equal(@"D:\OneDrive\Documents", favorites[2].Path);
        Assert.Equal("Documents", favorites[2].Title);
    }
}

public class FolderErrorTests
{
    [Theory]
    [InlineData(5, FolderErrorKind.Denied, "You don’t have permission to open “Secret”.")]
    [InlineData(2, FolderErrorKind.Gone, "“Secret” no longer exists.")]
    [InlineData(3, FolderErrorKind.Gone, "“Secret” no longer exists.")]
    [InlineData(267, FolderErrorKind.NotAFolder, "“Secret” is a file, not a folder.")]
    [InlineData(53, FolderErrorKind.Unreachable, "Windows can’t reach “Secret”. Check the network connection.")]
    public void TheErrorCodeDecidesTheSentence(int code, FolderErrorKind kind, string message)
    {
        var error = FolderError.Describe(@"C:\Temp\Secret", code, "raw system text");
        Assert.Equal(kind, error.Kind);
        Assert.Equal(message, error.Message);
        Assert.Null(error.Detail); // our own words need no system text under them
    }

    [Fact]
    public void ADriveThatIsNotReadySaysSo()
    {
        var error = FolderError.Describe(@"E:\", 21);
        Assert.Equal(FolderErrorKind.NotReady, error.Kind);
        Assert.StartsWith("“E:\\” isn’t ready.", error.Message);
    }

    [Fact]
    public void AnythingElseIsOneSentencePlusTheSystemsWords()
    {
        var error = FolderError.Describe(@"C:\Temp\Odd", 1392, "The file or directory is corrupted and unreadable.\r\n");
        Assert.Equal(FolderErrorKind.Other, error.Kind);
        Assert.Equal("Super Explorer can’t open “Odd”.", error.Message);
        Assert.Equal("The file or directory is corrupted and unreadable.", error.Detail);
        Assert.Null(FolderError.Describe(@"C:\Temp\Odd", 1392, "  ").Detail);
    }

    [Fact]
    public void GoneMeansTheFolderIsNotThere()
    {
        Assert.True(FolderError.Describe(@"C:\x", 3).IsGone);
        Assert.True(FolderError.Describe(@"C:\x", 267).IsGone);
        Assert.False(FolderError.Describe(@"C:\x", 5).IsGone);
    }
}
