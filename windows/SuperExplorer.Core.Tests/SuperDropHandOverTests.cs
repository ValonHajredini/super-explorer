using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

/// <summary>w_56 (NB3b): the hand-over between the app and the tray helper, ported from the Mac's NB3b tests.</summary>
public class SuperDropHandOverTests
{
    private static readonly SuperDropHandOverRules.Role Active = SuperDropHandOverRules.Role.Active;

    [Fact]
    public void TheHelpersRoleSwitchOffOrAReplacedBuildQuitsAppRunningIdlesOtherwiseActive()
    {
        Assert.Equal(SuperDropHandOverRules.Role.Quit, SuperDropHandOverRules.RoleFor(false, false));
        Assert.Equal(SuperDropHandOverRules.Role.Quit, SuperDropHandOverRules.RoleFor(false, true));
        Assert.Equal(SuperDropHandOverRules.Role.Quit, SuperDropHandOverRules.RoleFor(true, false, buildIsCurrent: false));
        Assert.Equal(SuperDropHandOverRules.Role.Idle, SuperDropHandOverRules.RoleFor(true, true));
        Assert.Equal(Active, SuperDropHandOverRules.RoleFor(true, false));
    }

    [Fact]
    public void TheAppWaitsForAHelperThatAnnouncesForAtMostThreeSeconds()
    {
        Assert.True(SuperDropHandOverRules.AppMustWait(true, 0));
        Assert.True(SuperDropHandOverRules.AppMustWait(true, 2.9));
        Assert.False(SuperDropHandOverRules.AppMustWait(true, 3.0));
        Assert.False(SuperDropHandOverRules.AppMustWait(false, 0));
        Assert.True(SuperDropHandOverRules.PollSeconds <= 0.5 && SuperDropHandOverRules.AppWaitSeconds >= 2 * SuperDropHandOverRules.PollSeconds,
            "the helper looks at least twice within the app's wait");
    }

    [Fact]
    public void GoingQuietStopsTheNetworkBeforeItLetsGoOfTheLock()
    {
        var steps = SuperDropHandOverRules.GoingQuiet;
        Assert.Equal(SuperDropHandOverRules.QuietStep.ReleaseAnnouncingLock, steps[^1]);
        Assert.True(steps.ToList().IndexOf(SuperDropHandOverRules.QuietStep.StopAdvertising) < steps.ToList().IndexOf(SuperDropHandOverRules.QuietStep.ReleaseAnnouncingLock));
        Assert.True(steps.ToList().IndexOf(SuperDropHandOverRules.QuietStep.StopListening) < steps.ToList().IndexOf(SuperDropHandOverRules.QuietStep.ReleaseAnnouncingLock));
    }

    [Fact]
    public void ABuildIsCurrentOnlyWhileTheFileOnDiskIsTheSameVersionAndAnUpdateIsToldFromAMissingFile()
    {
        Assert.True(SuperDropHandOverRules.BuildIsCurrent("0.9.18", "0.9.18"));
        Assert.False(SuperDropHandOverRules.BuildIsCurrent("0.9.18", "0.9.19"));
        Assert.False(SuperDropHandOverRules.BuildIsCurrent("0.9.18", null));
        Assert.True(SuperDropHandOverRules.ReplacedByNewer(false, "0.9.19"));
        Assert.False(SuperDropHandOverRules.ReplacedByNewer(false, null));
        Assert.False(SuperDropHandOverRules.ReplacedByNewer(true, "0.9.18"));
    }

    [Fact]
    public void TheSwitchIsOffByDefaultAndADamagedOrWronglyTypedFileNeverTurnsItOn()
    {
        Assert.False(SuperDropBackgroundSettings.FromJson(null).ReceiveWhenClosed);
        Assert.False(SuperDropBackgroundSettings.FromJson("").ReceiveWhenClosed);
        Assert.False(SuperDropBackgroundSettings.FromJson("{ not json").ReceiveWhenClosed);
        Assert.False(SuperDropBackgroundSettings.FromJson("{\"receiveWhenClosed\": \"yes\"}").ReceiveWhenClosed);
        Assert.False(SuperDropBackgroundSettings.FromJson("{\"receiveWhenClosed\": 1}").ReceiveWhenClosed);
        Assert.False(SuperDropBackgroundSettings.FromJson("[true]").ReceiveWhenClosed);
        Assert.True(SuperDropBackgroundSettings.FromJson("{\"receiveWhenClosed\": true}").ReceiveWhenClosed);
        Assert.True(SuperDropBackgroundSettings.FromJson(new SuperDropBackgroundSettings(true).ToJson()).ReceiveWhenClosed);
        var files = new SuperDropMemoryFiles();
        Assert.False(SuperDropBackgroundSettings.Read(files).ReceiveWhenClosed);
    }

    [Fact]
    public void TheRunValueIsWrittenOnlyForASwitchThatIsOnAndReplacedWhenStale()
    {
        var command = SuperDropHelperRun.Command(@"C:\Apps\Super Explorer\SuperExplorer.exe");
        Assert.Equal("\"C:\\Apps\\Super Explorer\\SuperExplorer.exe\" --superdrop-helper", command);
        Assert.Equal(SuperDropHelperRun.Action.None, SuperDropHelperRun.Plan(false, null, command));
        Assert.Equal(SuperDropHelperRun.Action.Remove, SuperDropHelperRun.Plan(false, command, command));
        Assert.Equal(SuperDropHelperRun.Action.Write, SuperDropHelperRun.Plan(true, null, command));
        Assert.Equal(SuperDropHelperRun.Action.None, SuperDropHelperRun.Plan(true, command, command));
        Assert.Equal(SuperDropHelperRun.Action.None, SuperDropHelperRun.Plan(true, command.ToUpperInvariant(), command)); // Windows paths ignore case
        Assert.Equal(SuperDropHelperRun.Action.Write, SuperDropHelperRun.Plan(true, "\"D:\\Old\\SuperExplorer.exe\" --superdrop-helper", command)); // moved or updated
        Assert.NotEqual(SuperDropHelperRun.ValueName, "Super Explorer"); // not the "Start at sign-in" value
    }

    [Fact]
    public void TheAppStartsTheHelperAtLaunchAndAtQuitOnlyWhileTheSwitchIsOn()
    {
        Assert.True(SuperDropHelperRun.StartAtLaunch(true, true, false));
        Assert.False(SuperDropHelperRun.StartAtLaunch(true, true, true)); // never two
        Assert.False(SuperDropHelperRun.StartAtLaunch(true, false, false));
        Assert.False(SuperDropHelperRun.StartAtLaunch(false, true, false));
        Assert.True(SuperDropHelperRun.StartAtQuit(true, false));
        Assert.False(SuperDropHelperRun.StartAtQuit(true, true));
        Assert.False(SuperDropHelperRun.StartAtQuit(false, false));
    }

    [Fact]
    public void NamesAreOfTheUserDataFolderAndIgnoreCase()
    {
        var a = SuperDropHandOverNames.Key(@"C:\Users\Public\se-a");
        Assert.Equal(16, a.Length);
        Assert.Equal(a, SuperDropHandOverNames.Key(@"c:\users\public\SE-A"));
        Assert.NotEqual(a, SuperDropHandOverNames.Key(@"C:\Users\Public\se-b"));
        Assert.NotEqual(SuperDropHandOverNames.HelperMutex(@"C:\x"), SuperDropHandOverNames.Signal(@"C:\x"));
        Assert.StartsWith("Local\\", SuperDropHandOverNames.HelperMutex(@"C:\x"));
    }

    [Fact]
    public void TheTrayMenuListsEachQuestionWithAcceptAndDeclineAndKeepsTheThreeLines()
    {
        var empty = SuperDropTrayMenu.Build([]);
        Assert.Equal(["open-app", "open-settings", "separator:end", "turn-off"], empty.Select(l => l.Id));
        var lines = SuperDropTrayMenu.Build([new("t1", "Anna-PC", "“report.pdf” · 2 KB", "123 456")]);
        Assert.Equal("question:t1", lines[0].Id);
        Assert.False(lines[0].Enabled);
        Assert.Contains("Anna-PC", lines[0].Text);
        Assert.Contains("Code 123 456", lines[0].Text);
        Assert.Equal(["accept:t1", "decline:t1"], lines.Skip(1).Take(2).Select(l => l.Id));
        Assert.True(lines.Skip(1).Take(2).All(l => l.Enabled));
        Assert.Equal("turn-off", lines[^1].Id);
        // a hostile name stays one plain line
        var hostile = SuperDropTrayMenu.Build([new("t2", "Evil\r\n\u202ePC", "files")]);
        Assert.DoesNotContain('\n', hostile[0].Text);
        Assert.DoesNotContain('\u202e', hostile[0].Text);
        // a crowd of questions is cut, with a word about the rest
        var many = SuperDropTrayMenu.Build(Enumerable.Range(0, 12).Select(i => new SuperDropTrayQuestion("t" + i, "PC", "x")).ToList());
        Assert.Equal(SuperDropTrayMenu.MaxQuestions, many.Count(l => l.Id.StartsWith("accept:")));
        Assert.Contains(many, l => l.Id == "more");
    }

    [Fact]
    public void TheTooltipSaysHowManyQuestionsWait()
    {
        Assert.DoesNotContain("waiting", SuperDropTrayMenu.Tooltip(0));
        Assert.Contains("1 question is waiting", SuperDropTrayMenu.Tooltip(1));
        Assert.Contains("3 questions are waiting", SuperDropTrayMenu.Tooltip(3));
    }
}
