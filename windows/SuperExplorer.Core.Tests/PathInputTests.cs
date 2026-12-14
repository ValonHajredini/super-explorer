namespace SuperExplorer.Core.Tests;

/// <summary>w_04 · The address bar's rules, on a real folder tree.</summary>
public sealed class PathInputTests : IDisposable
{
    private readonly string root;
    private readonly string home;
    private readonly string outer;

    public PathInputTests()
    {
        outer = PathInput.AsSpelledOnDisk(Path.Combine(Path.GetTempPath(), "se-pathinput-" + Guid.NewGuid().ToString("N")[..8]));
        root = Path.Combine(outer, "root");
        home = Path.Combine(outer, "home");
        foreach (var folder in new[] { "Alpha", @"Alpha\Inner", "alphabet", "Beta", ".config", "with space", "item2", "item10", "Übergröße", "Secret" })
            Directory.CreateDirectory(Path.Combine(root, folder));
        for (var i = 0; i < 15; i++) Directory.CreateDirectory(Path.Combine(root, "many", $"d{i:00}"));
        Directory.CreateDirectory(Path.Combine(home, "Documents"));
        File.WriteAllText(Path.Combine(root, "Notes.md"), "x");
        File.WriteAllText(Path.Combine(root, "Alphafile.txt"), "x");
        File.SetAttributes(Path.Combine(root, "Secret"), FileAttributes.Hidden | FileAttributes.Directory);
    }

    public void Dispose()
    {
        File.SetAttributes(Path.Combine(root, "Secret"), FileAttributes.Directory);
        Directory.Delete(outer, recursive: true);
    }

    private string At(string relative) => Path.Combine(root, relative);
    private PathInput.Resolution Resolve(string text, string? cwd = null) => PathInput.Resolve(text, cwd ?? root, home);
    private IReadOnlyList<string> Suggest(string text, bool hidden = false) => PathInput.Suggestions(text, root, home, hidden);

    [Theory]
    [InlineData("  C:\\a  ", "C:\\a")]
    [InlineData("\"C:\\a b\"", "C:\\a b")]
    [InlineData("'C:\\a'", "C:\\a")]
    [InlineData("“C:\\a”", "C:\\a")]
    [InlineData("\"unbalanced", "\"unbalanced")]
    [InlineData("\"", "\"")]
    public void QuotesAreStripped(string typed, string expected) => Assert.Equal(expected, PathInput.StripQuotes(typed));

    [Theory]
    [InlineData("C:/Users/me", @"C:\Users\me")]
    [InlineData("~", @"C:\h")]
    [InlineData(@"~\Docs\", @"C:\h\Docs\")]
    [InlineData("~/Docs", @"C:\h\Docs")]
    [InlineData("~nobody", "~nobody")]
    [InlineData("%TOOLS%/bin", @"D:\tools\bin")]
    [InlineData("\"%tools%\\x\"", @"D:\tools\x")]
    [InlineData(@"C:\100%\%nope%", @"C:\100%\%nope%")]
    [InlineData("%nope%TOOLS%", @"%nopeD:\tools")]
    [InlineData("file:///C:/My%20Docs", @"C:\My Docs")]
    [InlineData("file://localhost/C:/x", @"C:\x")]
    [InlineData("file://server/share/x", @"\\server\share\x")]
    [InlineData(@"\\server\share", @"\\server\share")]
    public void TypedTextIsCleaned(string typed, string expected) =>
        Assert.Equal(expected, PathInput.Clean(typed, @"C:\h",
            name => name.Equals("TOOLS", StringComparison.OrdinalIgnoreCase) ? @"D:\tools" : null));

    [Fact]
    public void UserProfileExpandsFromTheRealEnvironment() =>
        Assert.Equal(Environment.GetEnvironmentVariable("USERPROFILE") + @"\x", PathInput.Clean(@"%USERPROFILE%\x", home));

    [Fact]
    public void AFolderOpensHoweverItIsWritten()
    {
        var alpha = new PathInput.FolderTarget(At("Alpha"));
        Assert.Equal(alpha, Resolve(At("Alpha")));
        Assert.Equal(alpha, Resolve(At("Alpha") + @"\"));
        Assert.Equal(alpha, Resolve($"\"{At("Alpha")}\""));
        Assert.Equal(alpha, Resolve(new Uri(At("Alpha")).AbsoluteUri));
        Assert.Equal(alpha, Resolve("Alpha"));
        Assert.Equal(alpha, Resolve("./Alpha"));
        Assert.Equal(alpha, Resolve(@"..\Alpha", At("Beta")));
        Assert.Equal(alpha, Resolve(At("Alpha")[2..])); // "\x": from the root of the drive we are on
        Assert.Equal(new PathInput.FolderTarget(At("with space")), Resolve("  with space "));
        Assert.Equal(new PathInput.FolderTarget(Path.Combine(home, "Documents")), Resolve("~/Documents"));
    }

    [Fact]
    public void EveryNameIsSpelledAsTheDiskHasIt()
    {
        var folder = (PathInput.FolderTarget)Resolve(At(@"ALPHA\inner").ToLowerInvariant());
        Assert.Equal(At(@"Alpha\Inner"), folder.Path);
        var file = (PathInput.FileTarget)Resolve("notes.MD");
        Assert.Equal(At("Notes.md"), file.Select);
        Assert.Equal(root, file.Folder);
    }

    [Fact]
    public void AJunctionKeepsItsOwnPath()
    {
        var link = At("Link");
        using var made = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(
            "cmd.exe", $"/c mklink /J \"{link}\" \"{At("Alpha")}\"") { CreateNoWindow = true, UseShellExecute = false })!;
        made.WaitForExit();
        Assert.Equal(0, made.ExitCode);
        try { Assert.Equal(new PathInput.FolderTarget(Path.Combine(link, "Inner")), Resolve(@"link\inner") is PathInput.FolderTarget f ? f with { Path = f.Path.Replace(@"\link\", @"\Link\") } : null); }
        finally { Directory.Delete(link); }
    }

    [Fact]
    public void WhatIsNotThereSaysSo()
    {
        Assert.Equal(new PathInput.Failure($"“{At("nope")}” doesn’t exist."), Resolve("nope"));
        Assert.IsType<PathInput.Failure>(Resolve(@"Notes.md\x"));
        Assert.IsType<PathInput.Failure>(Resolve("a*b"));
        Assert.IsType<PathInput.Failure>(Resolve("a<b>"));
        Assert.Equal(new PathInput.Failure("Type a path to go to."), Resolve(" \"\" "));
        Assert.IsType<PathInput.Failure>(Resolve("file:"));
    }

    [Fact]
    public void SubfoldersAreSuggestedForTheLastSegment()
    {
        Assert.Equal([At("Alpha"), At("alphabet")], Suggest("al"));
        Assert.Equal([At("Alpha"), At("alphabet")], Suggest(At("ALP")), StringComparer.OrdinalIgnoreCase);
        Assert.Equal([At("item2"), At("item10")], Suggest("item"));
        Assert.Equal([At("Übergröße")], Suggest("ube"));
        Assert.Equal([At(@"Alpha\Inner")], Suggest(@"Alpha\"));
        Assert.Equal([At(@"Alpha\Inner")], Suggest("Alpha/in"));
        Assert.Equal(PathInput.MaxSuggestions, Suggest(@"many\").Count);
        Assert.Equal([Path.Combine(home, "Documents")], Suggest("~/Do"));
        Assert.Equal([home], Suggest("~"));
        Assert.Empty(Suggest(""));
        Assert.Empty(Suggest("zzz"));
        Assert.Empty(Suggest(@"nope\x"));
        Assert.Empty(Suggest("C:"));
    }

    [Fact]
    public void HiddenFoldersAreOfferedOnlyWhenAskedFor()
    {
        Assert.Empty(Suggest("Sec"));
        Assert.Equal([At("Secret")], Suggest("Sec", hidden: true));
        Assert.Equal([At(".config")], Suggest(".c"));
    }

    [Fact]
    public void CrumbsStartAtTheRoot()
    {
        Assert.Equal([new Crumb(@"C:\", "C:"), new Crumb(@"C:\a", "a"), new Crumb(@"C:\a\b", "b")], Crumb.Of(@"c:\a\b"));
        Assert.Equal([new Crumb(@"\\s\h", @"\\s\h"), new Crumb(@"\\s\h\x", "x")], Crumb.Of(@"\\s\h\x"));
        Assert.Equal(@"C:\", PathInput.Completion(@"C:\"));
        Assert.Equal(@"C:\a\", PathInput.Completion(@"C:\a"));
    }
}
