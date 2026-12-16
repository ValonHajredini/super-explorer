namespace SuperExplorer.Core.Tests;

public class KeyChordTests
{
    [Theory]
    [InlineData("ctrl+h", "h", KeyModifiers.Ctrl)]
    [InlineData("Ctrl+Shift+N", "n", KeyModifiers.Ctrl | KeyModifiers.Shift)]
    [InlineData("alt+up", "up", KeyModifiers.Alt)]
    [InlineData("enter", "enter", KeyModifiers.None)]
    [InlineData("return", "enter", KeyModifiers.None)]
    [InlineData("control+alt+delete", "delete", KeyModifiers.Ctrl | KeyModifiers.Alt)]
    [InlineData("ctrl++", "+", KeyModifiers.Ctrl)]
    [InlineData("f5", "f5", KeyModifiers.None)]
    [InlineData("ctrl+shift+.", ".", KeyModifiers.Ctrl | KeyModifiers.Shift)]
    [InlineData("esc", "escape", KeyModifiers.None)]
    public void ParsesTheSpecMenusAndTestsShare(string spec, string key, KeyModifiers modifiers) =>
        Assert.Equal(new KeyChord(key, modifiers), KeyChord.Parse(spec));

    [Theory]
    [InlineData("")]
    [InlineData("hyper+h")]
    [InlineData("ctrl+notakey")]
    [InlineData("f99")]
    public void RefusesWhatIsNoShortcut(string spec) => Assert.Null(KeyChord.Parse(spec));

    [Fact]
    public void ReadsTheWayWindowsWritesShortcuts()
    {
        Assert.Equal("Ctrl+H", KeyChord.Parse("ctrl+h").ToString());
        Assert.Equal("Ctrl+Alt+Shift+N", KeyChord.Parse("shift+alt+ctrl+n").ToString());
        Assert.Equal("Alt+Up", KeyChord.Parse("alt+up").ToString());
        Assert.Equal("Enter", KeyChord.Parse("enter").ToString());
    }
}

public class ContributionListTests
{
    private sealed record Item(string Id, int Order = 100, bool Placeholder = false) : IContribution;

    [Fact]
    public void LowerOrderFirstAndTiesKeepRegistrationOrder()
    {
        var list = new ContributionList<Item>();
        list.Add(new Item("c", 30));
        list.Add(new Item("a", 10));
        list.Add(new Item("b1", 20));
        list.Add(new Item("b2", 20));
        Assert.Equal(["a", "b1", "b2", "c"], list.Items.Select(i => i.Id));
        Assert.Equal(30, list["c"]!.Order);
        Assert.Null(list["nope"]);
    }

    [Fact]
    public void ASecondContributionWithTheSameIdIsRefusedAndRemembered()
    {
        var list = new ContributionList<Item>();
        Assert.True(list.Add(new Item("x", 10)));
        Assert.False(list.Add(new Item("x", 99)));
        Assert.Equal(1, list.Count);
        Assert.Equal(10, list["x"]!.Order);
        Assert.Equal(["x"], list.RefusedIds);
    }

    [Fact]
    public void APlaceholderGivesWayToTheRealThing()
    {
        var list = new ContributionList<Item>();
        list.Add(new Item("icon", 20, Placeholder: true));
        Assert.True(list.Add(new Item("icon", 20), replacing: existing => existing.Placeholder));
        Assert.False(list["icon"]!.Placeholder);
        Assert.False(list.Add(new Item("icon", 20), replacing: existing => existing.Placeholder)); // a real one stays
        Assert.Equal(1, list.Count);
    }
}
