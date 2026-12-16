using System.Text;
using SuperExplorer.Core;
using Xunit;

namespace SuperExplorer.Core.Tests;

public sealed class TerminalTests
{
    private static TabState Tab(params string[] modes) => TabAt(0, modes);

    private static TabState TabAt(int active, params string[] modes)
    {
        var panes = modes.Select((mode, i) => new PaneState($@"C:\p{i}", mode)).ToList();
        var layout = panes.Count switch { 1 => TabLayout.Single, 2 => TabLayout.Right, _ => TabLayout.Quad };
        return new TabState(panes, panes[active].Id, layout: layout);
    }

    private const string L = PaneViewModes.List;
    private const string T = PaneViewModes.Terminal;
    private static string Modes(TabState tab) => string.Join(",", tab.Panes.Select(p => p.ViewMode));

    // MARK: where a terminal goes

    [Fact]
    public void OnePaneSplitsRightAndTheTerminalFollowsIt()
    {
        var tab = Tab(L);
        var origin = tab.Panes[0].Id;
        var placed = tab.PlaceTerminal(@"C:\p0", origin)!.Value;
        Assert.Equal("list,terminal", Modes(tab));
        Assert.Equal(TabLayout.Right, tab.Layout);
        Assert.Equal(placed.Id, tab.ActivePaneId);
        Assert.Equal(origin, tab.FollowTarget(placed.Id));
    }

    [Fact]
    public void TheNeighbourTurnsIntoTheTerminalButNotTheLastFilePane()
    {
        var tab = Tab(L, L);
        var placed = tab.PlaceTerminal(@"C:\x", tab.Panes[0].Id)!.Value;
        Assert.Equal("list,terminal", Modes(tab));
        Assert.Equal(tab.Panes[1].Id, placed.Id);

        // from the only file pane with a terminal beside it: the tab grows, nothing is replaced
        tab.PlaceTerminal(@"C:\y", tab.Panes[0].Id);
        Assert.Equal("list,terminal,terminal", Modes(tab));
    }

    [Fact]
    public void AFullTabAnswersWithTheNearestTerminal()
    {
        var tab = Tab(L, T, T, T);
        var placed = tab.PlaceTerminal(@"C:\x", tab.Panes[0].Id)!.Value;
        Assert.Equal(4, tab.Panes.Count);
        Assert.Equal(tab.Panes[1].Id, placed.Id);
        Assert.Empty(placed.Change.Added);
    }

    [Fact]
    public void TwoTerminalsNeverFollowOnePane()
    {
        var tab = Tab(L, L, T, T);
        var first = tab.FollowTarget(tab.Panes[2].Id);
        var second = tab.FollowTarget(tab.Panes[3].Id);
        Assert.NotNull(first);
        Assert.NotNull(second);
        Assert.NotEqual(first, second);
    }

    [Fact]
    public void ASmallerLayoutSaysWhichTerminalsItEnds()
    {
        var tab = Tab(L, T);
        Assert.Equal([tab.Panes[1].Id], tab.TerminalsEndedBy(TabLayout.Single));
        Assert.Empty(TabAt(1, L, T).TerminalsEndedBy(TabLayout.Single));
    }

    [Fact]
    public void ATabOfTerminalsGetsAListOnTheLeft()
    {
        var tab = Tab(T);
        var made = tab.RevealFilePane(tab.Panes[0].Id)!.Value;
        Assert.Equal("list,terminal", Modes(tab));
        Assert.Equal(made.Id, tab.ActivePaneId);
    }

    // MARK: quoting

    [Theory]
    [InlineData(@"C:\a b\x.txt", @"'C:\a b\x.txt'")]
    [InlineData(@"C:\it's $HOME `n & %PATH%", @"'C:\it''s $HOME `n & %PATH%'")]
    [InlineData("C:\\curly\u2019quote", "'C:\\curly\u2019\u2019quote'")]
    public void PowerShellPathsAreSingleQuoted(string path, string quoted) =>
        Assert.Equal(quoted, TerminalText.Quote(ShellKind.PowerShell, path));

    [Theory]
    [InlineData(@"C:\a & b", "\"C:\\a & b\"")]
    [InlineData(@"C:\100%PATH%", "\"C:\\100\"^%\"PATH\"^%\"\"")]
    public void CmdKeepsPercentOutsideTheQuotes(string path, string quoted) =>
        Assert.Equal(quoted, TerminalText.Quote(ShellKind.Cmd, path));

    [Theory]
    [InlineData(@"C:\it's $x `y", @"'/mnt/c/it'\''s $x `y'")]
    [InlineData(@"D:\", "'/mnt/d'")]
    [InlineData(@"\\wsl$\Ubuntu\home\a b", "'/home/a b'")]
    public void WslPathsAreMountsAndPosixQuoted(string path, string quoted) =>
        Assert.Equal(quoted, TerminalText.Quote(ShellKind.Wsl, path));

    [Fact]
    public void DroppedPathsNeverPressEnter()
    {
        var text = TerminalText.Paths(ShellKind.PowerShell, [@"C:\a", "C:\\bad\rname", @"C:\b"]);
        Assert.Equal(@"'C:\a' 'C:\b' ", text);
    }

    [Fact]
    public void APasteCannotLeaveItsBrackets() =>
        Assert.DoesNotContain("\u001b[201~", TerminalText.PasteText("a\u001b[20\u001b[201~1~\rrm"));

    [Fact]
    public void AWslFolderComesBackAsWindowsNamesIt()
    {
        Assert.Equal(@"C:\a b", TerminalText.FromWslPath("/mnt/c/a b", "Ubuntu"));
        Assert.Equal(@"\\wsl$\Ubuntu\home\x", TerminalText.FromWslPath("/home/x", "Ubuntu"));
        Assert.Null(TerminalText.FromWslPath("/home/x", null));
    }

    // MARK: following

    [Fact]
    public void TheShellMovesThePaneOnlyAfterTheUserTyped()
    {
        var follow = new TerminalFollow(@"C:\a");
        Assert.False(follow.ShellMoved(@"C:\b", @"C:\a", follow: true, userActed: false));
        Assert.True(follow.ShellMoved(@"C:\c", @"C:\a", follow: true, userActed: true));
        Assert.False(follow.ShellMoved(@"C:\d", @"C:\c", follow: false, userActed: true));
    }

    [Fact]
    public void APaneMoveIsToldOnceAndDoesNotComeBack()
    {
        var follow = new TerminalFollow(@"C:\a");
        var pane = new PaneState(@"C:\a").Id;
        Assert.Null(follow.PaneShows(pane, @"C:\a", true));
        Assert.Equal(@"C:\b", follow.PaneShows(pane, @"C:\b", true));
        follow.Asked(@"C:\b");
        Assert.False(follow.ShellMoved(@"C:\b", @"C:\b", true, true));
        Assert.Null(follow.PaneShows(pane, @"C:\b", true));
    }

    // MARK: busy, and what may be typed

    [Fact]
    public void NothingIsTypedIntoABusyShellOrAHalfLine()
    {
        var status = new TerminalStatus();
        Assert.False(status.CanType); // no mark yet
        status.Prompt();
        Assert.True(status.CanType);
        status.Input("git sta");
        Assert.False(status.CanType);
        status.Input("tus\r");
        Assert.False(status.CanType);
        Assert.True(status.IsBusy(0));
        status.Prompt();
        Assert.True(status.CanType);
        Assert.False(status.IsBusy(3)); // a background job at a prompt
    }

    [Fact]
    public void WhatWasTypedAheadKeepsTheNextLineUnclean()
    {
        var status = new TerminalStatus();
        status.Prompt();
        status.Input("sleep 1\r");
        status.Input("half");
        status.Prompt();
        Assert.False(status.CanType);
    }

    [Fact]
    public void TheTerminalsOwnAnswersAreNotTyping()
    {
        var status = new TerminalStatus();
        status.Prompt();
        status.Input("\u001b[3;5R");
        status.Input("\u001b[?1;2c\u001b[I");
        Assert.True(status.CanType);
        Assert.False(status.UserActed);
    }

    // MARK: marks, keys, the question

    [Fact]
    public void OnlyTheShellWithTheSecretSaysWhereItIs()
    {
        var folder = Convert.ToBase64String(Encoding.UTF8.GetBytes(@"C:\a;b"));
        Assert.Equal(@"C:\a;b", ShellLaunch.PromptFolder("s;P;" + folder, "s", ShellKind.PowerShell, null));
        Assert.Null(ShellLaunch.PromptFolder("other;P;" + folder, "s", ShellKind.PowerShell, null));
        Assert.Null(ShellLaunch.PromptFolder("s;P;***", "s", ShellKind.PowerShell, null));
        Assert.Equal(@"C:\x", ShellLaunch.PromptFolder(@"s;D;C:\x", "s", ShellKind.Cmd, null));
    }

    [Fact]
    public void TheShellsAreStartedWithoutTheUsersProfileInTests()
    {
        var programs = new ShellPrograms("ps.exe", "cmd.exe", "wsl.exe", @"C:\rc") { NoProfile = true };
        Assert.Contains("-NoProfile", ShellLaunch.Start(new(), programs, @"C:\a", @"C:\h", "s").CommandLine);
        Assert.EndsWith("/D", ShellLaunch.Start(new(ShellKind.Cmd), programs, @"C:\a", @"C:\h", "s").CommandLine);
        var wsl = ShellLaunch.Start(new(ShellKind.Wsl, "My Distro"), programs, @"C:\a b", @"C:\h", "s");
        Assert.Contains("-d \"My Distro\" --cd \"C:\\a b\"", wsl.CommandLine);
        Assert.Contains("-d Ubuntu-24.04 --cd C:\\work", ShellLaunch.Start(new TerminalSettings(ShellKind.Wsl, "Ubuntu-24.04"), programs, @"C:\work", @"C:\", "s").CommandLine);
        Assert.Equal("s", wsl.Environment["SUPEREXPLORER_SECRET"]);
    }

    [Fact]
    public void KeysAreTheShellsButTheAppsFew()
    {
        Assert.Contains("ctrl+`", TerminalRules.AppChords);
        foreach (var chord in new[] { "ctrl+c", "ctrl+w", "ctrl+t", "ctrl+f", "tab", "space", "escape" })
            Assert.DoesNotContain(chord, TerminalRules.AppChords);
        Assert.Equal(TerminalCommandTarget.None, TerminalRules.TargetOf("file.trash"));
        Assert.Equal(TerminalCommandTarget.FilePane, TerminalRules.TargetOf("go.enclosing"));
        Assert.Equal(TerminalCommandTarget.Same, TerminalRules.TargetOf("tab.new"));
    }

    [Fact]
    public void TheQuestionNamesWhatIsRunning()
    {
        var one = CloseTerminalQuestion.For([new("ping -t x", @"C:\a\proj")]);
        Assert.Equal("Close the terminal?", one.Title);
        Assert.Equal("“ping -t x” is still running in proj.", one.Message);
        Assert.Equal("Close the terminals?", CloseTerminalQuestion.For([new("a", @"C:\a"), new("b", @"C:\b")]).Title);
        Assert.Equal(81, CloseTerminalQuestion.Shortened(new string('x', 200)).Length);
    }

    [Fact]
    public void ADamagedSettingsFileTakesDefaults()
    {
        Assert.Equal(new TerminalSettings(), TerminalSettings.FromJson("{ nonsense"));
        var saved = new TerminalSettings(ShellKind.Wsl, "Ubuntu", false);
        Assert.Equal(saved, TerminalSettings.FromJson(saved.ToJson()));
    }

    [Fact]
    public async Task AFileCommandFromATerminalGoesToTheFilePaneAndListsNothingThere()
    {
        var model = new BrowserModel(new BrowserState(@"C:\a"), new NoFiles());
        var files = model.State.ActiveTab.ActivePaneId;
        var terminal = model.OpenTerminal(@"C:\a", files, newPane: false)!.Value;
        Assert.Equal(files, model.FilePane(terminal));
        await model.NavigateAsync(terminal, @"C:\b");
        Assert.Equal(@"C:\a", model.State.Pane(terminal)!.Path);
        Assert.Equal(@"C:\b", model.State.Pane(files)!.Path);
        model.CloseTerminal(terminal);
        Assert.Single(model.State.ActiveTab.Panes);
    }

    private sealed class NoFiles : IDirectoryLister
    {
        public Task<DirectoryListing> ListAsync(string folder, CancellationToken cancel = default) =>
            Task.FromResult(new DirectoryListing(folder, []));
    }
}
