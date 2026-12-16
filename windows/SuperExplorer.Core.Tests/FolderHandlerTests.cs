namespace SuperExplorer.Core.Tests;

public class FolderHandlerTests
{
    private const string Exe = @"C:\Apps\Super Explorer\SuperExplorer.exe";
    private const string Dir = FolderHandlerKeys.Directory;
    private const string Drv = FolderHandlerKeys.Drive;

    private static string Snapshot(MemoryRegistryStore store) =>
        string.Join("|", store.Log.Where(l => l.StartsWith("set")).Distinct().OrderBy(l => l));

    [Fact]
    public void SwitchingOnWritesTheVerbAndMakesItTheDefaultForFoldersAndDrives()
    {
        var registry = new MemoryRegistryStore();
        var result = FolderHandlerRules.Enable(registry, Exe);
        foreach (var root in new[] { Dir, Drv })
        {
            Assert.Equal("SuperExplorer", registry.GetValue(root + @"\shell", ""));
            Assert.Equal("Open in Super Explorer", registry.GetValue(root + @"\shell\SuperExplorer", ""));
            Assert.Equal($"\"{Exe}\" --folder-handler \"%1\"", registry.GetValue(root + @"\shell\SuperExplorer\command", ""));
        }
        Assert.True(result.State.IsOn);
        Assert.Empty(result.Skipped);
        Assert.True(result.State.Folders.DefaultIsOurs && result.State.Drives.DefaultIsOurs && result.State.WinE.DefaultIsOurs);
    }

    [Fact]
    public void WinEIsOverriddenWithOurCommandAndAnEmptyDelegateExecute()
    {
        var registry = new MemoryRegistryStore();
        FolderHandlerRules.Enable(registry, Exe);
        const string key = @"Software\Classes\CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}\shell\opennewwindow\command";
        Assert.Equal($"\"{Exe}\" --folder-handler", registry.GetValue(key, ""));
        Assert.Equal("", registry.GetValue(key, "DelegateExecute"));
    }

    [Fact]
    public void NothingOutsideTheThreeRootsIsEverTouched()
    {
        var registry = new MemoryRegistryStore();
        FolderHandlerRules.Enable(registry, Exe);
        FolderHandlerRules.Disable(registry);
        Assert.All(registry.Log, line => Assert.Contains(
            FolderHandlerKeys.Roots, root => line.Contains(root, StringComparison.OrdinalIgnoreCase)));
        Assert.False(RegistryGuard.IsAllowed(@"Software\Classes\.txt"));
        Assert.False(RegistryGuard.IsAllowed(@"Software\Classes\Directory\..\.txt"));
        Assert.False(RegistryGuard.IsAllowed(@"Software\Classes\DirectoryX"));
        Assert.False(RegistryGuard.IsAllowed(@"Software\Microsoft\Windows\CurrentVersion\Run"));
        Assert.True(RegistryGuard.IsAllowed(@"software\classes\directory\shell"));
        Assert.Throws<InvalidOperationException>(() => registry.SetValue(@"Software\Microsoft\Windows\CurrentVersion\Run", "x", "y"));
    }

    [Fact]
    public void SwitchingOffRemovesEverythingWeWroteAndLeavesNoKeyBehind()
    {
        var registry = new MemoryRegistryStore();
        FolderHandlerRules.Enable(registry, Exe);
        var state = FolderHandlerRules.Disable(registry);
        Assert.False(state.IsOn);
        foreach (var root in FolderHandlerKeys.Roots) Assert.False(registry.KeyExists(root), root);
    }

    [Fact]
    public void SwitchingOffLeavesOtherProgramsValuesAlone()
    {
        var registry = new MemoryRegistryStore();
        // another program has its own verb under Directory\shell and a value on the class; the shell key has no default of its own
        registry.SetValue(Dir + @"\shell\Terminal\command", "", "wt.exe -d \"%1\"");
        registry.SetValue(Dir, "FriendlyTypeName", "Folder");
        registry.SetValue(FolderHandlerKeys.WinE, "Note", "another");
        FolderHandlerRules.Enable(registry, Exe);
        FolderHandlerRules.Disable(registry);
        Assert.Equal("wt.exe -d \"%1\"", registry.GetValue(Dir + @"\shell\Terminal\command", ""));
        Assert.Equal("Folder", registry.GetValue(Dir, "FriendlyTypeName"));
        Assert.Equal("another", registry.GetValue(FolderHandlerKeys.WinE, "Note"));
        Assert.Null(registry.GetValue(Dir + @"\shell", ""));
        Assert.False(registry.KeyExists(Dir + @"\shell\SuperExplorer"));
        Assert.False(registry.KeyExists(Drv));
    }

    [Fact]
    public void AnotherProgramsDefaultVerbIsNeverOverwrittenAndIsNamed()
    {
        var registry = new MemoryRegistryStore();
        registry.SetValue(Dir + @"\shell", "", "OpenWithFiles");
        registry.SetValue(Dir + @"\shell\OpenWithFiles\command", "", "\"C:\\Tools\\Files.exe\" \"%1\"");
        var result = FolderHandlerRules.Enable(registry, Exe);
        Assert.Equal("OpenWithFiles", registry.GetValue(Dir + @"\shell", ""));
        Assert.False(registry.KeyExists(Dir + @"\shell\SuperExplorer"));
        Assert.Equal("Files", result.State.Folders.Other);
        Assert.Equal("Files", result.State.OtherName);
        Assert.Contains(result.Skipped, s => s.Contains("Files"));
        // the drives and Win+E were free, so they are ours
        Assert.True(result.State.Drives.DefaultIsOurs);
        Assert.True(result.State.WinE.DefaultIsOurs);
        // and switching off leaves the other program's default where it is
        FolderHandlerRules.Disable(registry);
        Assert.Equal("OpenWithFiles", registry.GetValue(Dir + @"\shell", ""));
    }

    [Fact]
    public void AnotherProgramHoldingWinEIsLeftAlone()
    {
        var registry = new MemoryRegistryStore();
        registry.SetValue(FolderHandlerKeys.WinECommand, "", "\"C:\\Tools\\Files.exe\"");
        registry.SetValue(FolderHandlerKeys.WinECommand, "DelegateExecute", "");
        var result = FolderHandlerRules.Enable(registry, Exe);
        Assert.Equal("\"C:\\Tools\\Files.exe\"", registry.GetValue(FolderHandlerKeys.WinECommand, ""));
        Assert.Equal("Files", result.State.WinE.Other);
        FolderHandlerRules.Disable(registry);
        Assert.Equal("\"C:\\Tools\\Files.exe\"", registry.GetValue(FolderHandlerKeys.WinECommand, ""));
        Assert.Equal("", registry.GetValue(FolderHandlerKeys.WinECommand, "DelegateExecute"));
    }

    [Fact]
    public void ADefaultAnotherProgramTookAfterUsIsNotRemovedWhenSwitchingOff()
    {
        var registry = new MemoryRegistryStore();
        FolderHandlerRules.Enable(registry, Exe);
        registry.SetValue(Dir + @"\shell", "", "Theirs");
        var state = FolderHandlerRules.Read(registry);
        Assert.True(state.Folders.VerbIsOurs);
        Assert.False(state.Folders.DefaultIsOurs);
        Assert.Equal("Theirs", state.Folders.Other);
        FolderHandlerRules.Disable(registry);
        Assert.Equal("Theirs", registry.GetValue(Dir + @"\shell", ""));
        Assert.False(registry.KeyExists(Dir + @"\shell\SuperExplorer"));
    }

    [Fact]
    public void TheStateIsReadAfreshAndOurEntryIsRecognisedWhereverTheProgramMoved()
    {
        var registry = new MemoryRegistryStore();
        FolderHandlerRules.Enable(registry, @"D:\old\SuperExplorer.exe");
        Assert.True(FolderHandlerRules.Read(registry).IsOn);
        FolderHandlerRules.Enable(registry, @"E:\new place\SuperExplorer.exe"); // switching on again refreshes the path
        Assert.Contains("new place", registry.GetValue(Dir + @"\shell\SuperExplorer\command", ""));
        Assert.True(FolderHandlerRules.IsOurCommand("\"X:\\a b\\SuperExplorer.exe\" --folder-handler \"%1\""));
        Assert.False(FolderHandlerRules.IsOurCommand("\"X:\\a b\\Other.exe\" \"%1\""));
        Assert.False(FolderHandlerRules.IsOurCommand(null));
    }

    [Fact]
    public void OurVerbAloneIsNotTheSwitchBeingOn()
    {
        // what the installer's "Open in Super Explorer" right-click task writes: the verb, not the default
        var registry = new MemoryRegistryStore();
        registry.SetValue(Dir + @"\shell\SuperExplorer", "", "Open in Super Explorer");
        registry.SetValue(Dir + @"\shell\SuperExplorer\command", "", $"\"{Exe}\" --folder-handler \"%1\"");
        var state = FolderHandlerRules.Read(registry);
        Assert.False(state.IsOn);       // a double-click still opens Explorer, so the box must not read "on"
        Assert.True(state.HasAnything); // but it is ours to clean up
        FolderHandlerRules.Enable(registry, Exe);
        Assert.True(FolderHandlerRules.Read(registry).IsOn);
        Assert.Equal("SuperExplorer", registry.GetValue(Dir + @"\shell", ""));
    }

    [Fact]
    public void ADanglingDefaultOfOurNameIsOursToRemove()
    {
        var registry = new MemoryRegistryStore();
        registry.SetValue(Dir + @"\shell", "", "SuperExplorer");
        Assert.True(FolderHandlerRules.Read(registry).IsOn);
        FolderHandlerRules.Disable(registry);
        Assert.False(registry.KeyExists(Dir));
    }

    [Fact]
    public void TheFileStandInIsReadAfreshAndKeepsWhatWasWritten()
    {
        var file = Path.Combine(Path.GetTempPath(), "se-test-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            var registry = new FileRegistryStore(file);
            Assert.False(FolderHandlerRules.Read(registry).IsOn);
            FolderHandlerRules.Enable(registry, Exe);
            Assert.True(FolderHandlerRules.Read(new FileRegistryStore(file)).IsOn); // another reader sees it
            // a test (or Windows) changes the file behind the store's back
            File.WriteAllText(file, "{}");
            Assert.False(FolderHandlerRules.Read(registry).IsOn);
            File.WriteAllText(file, "{\"Software\\\\Microsoft\\\\x\": {\"a\": \"b\"}}"); // a key outside the roots is ignored
            Assert.False(registry.KeyExists(FolderHandlerKeys.Directory));
        }
        finally { File.Delete(file); }
    }

    // MARK: the launch

    private static LaunchDecision Decide(bool alt, params string[] args) => FolderHandlerLaunch.Decide(args, alt);

    [Fact]
    public void AnOrdinaryLaunchIsLeftAlone() =>
        Assert.Equal(LaunchKind.Ordinary, Decide(true, @"C:\Users").Kind);

    [Fact]
    public void AFolderHandedByOurVerbOpensHere()
    {
        var d = Decide(false, "--folder-handler", @"C:\Users\Public");
        Assert.Equal(LaunchKind.Open, d.Kind);
        Assert.Equal([@"C:\Users\Public"], d.Arguments);
        Assert.Equal(LaunchKind.Open, Decide(false, "--folder-handler", @"D:\").Kind);
        Assert.Equal(LaunchKind.Open, Decide(false, "--folder-handler", @"\\server\share\a b").Kind);
    }

    [Fact]
    public void AltKeepsTheFolderInExplorer()
    {
        var d = Decide(true, "--folder-handler", @"C:\Users\Public");
        Assert.Equal(LaunchKind.Explorer, d.Kind);
        Assert.Equal(@"C:\Users\Public", d.Target);
    }

    [Theory]
    [InlineData("shell:Downloads")]
    [InlineData("::{26EE0668-A00A-44D7-9371-BEB064C98683}")]
    [InlineData("::{645FF040-5081-101B-9F08-00AA002F954E}")]
    [InlineData("ms-settings:")]
    [InlineData("https://example.com")]
    [InlineData("%1")]
    [InlineData(@"C:\$Recycle.Bin\S-1-5-21")]
    [InlineData(@"relative\path")]
    public void PlacesWithoutARealPathGoBackToExplorer(string target)
    {
        var d = Decide(false, "--folder-handler", target);
        Assert.Equal(LaunchKind.Explorer, d.Kind);
        Assert.Equal(target, d.Target);
    }

    [Fact]
    public void WinEPassesNoFolderAndOpensHome()
    {
        Assert.Equal(LaunchKind.OpenHome, Decide(false, "--folder-handler").Kind);
        Assert.Equal(LaunchKind.Explorer, Decide(true, "--folder-handler").Kind); // Alt+Win+E: Explorer, no argument
        Assert.Null(Decide(true, "--folder-handler").Target);
    }

    [Fact]
    public void TheProgramOfACommandIsNamedByItsFile()
    {
        Assert.Equal("Files", FolderHandlerRules.ProgramOf("\"C:\\a b\\Files.exe\" \"%1\""));
        Assert.Equal("wt", FolderHandlerRules.ProgramOf("wt.exe -d \"%1\""));
    }
}
