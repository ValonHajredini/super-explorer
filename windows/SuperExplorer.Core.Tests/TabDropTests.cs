namespace SuperExplorer.Core.Tests;

public class TabDropTests
{
    [Theory]
    [InlineData(@"C:\a\x.txt", @"C:\b", false, false, TabDropEffect.Move)]
    [InlineData(@"C:\a\x.txt", @"c:\b", false, false, TabDropEffect.Move)]
    [InlineData(@"D:\a\x.txt", @"C:\b", false, false, TabDropEffect.Copy)]
    [InlineData(@"C:\a\x.txt", @"C:\b", true, false, TabDropEffect.Copy)]
    [InlineData(@"D:\a\x.txt", @"C:\b", false, true, TabDropEffect.Move)]
    [InlineData(@"C:\a\x.txt", @"C:\b", true, true, TabDropEffect.None)]
    [InlineData(@"C:\a\x.txt", @"C:\A", false, false, TabDropEffect.None)] // already there
    [InlineData(@"C:\a\x.txt", @"C:\a", true, false, TabDropEffect.Copy)] // Ctrl makes a copy beside it
    [InlineData(@"C:\a", @"C:\a", true, false, TabDropEffect.None)] // a folder onto itself
    [InlineData(@"\\server\one\x", @"\\server\two", false, false, TabDropEffect.Copy)]
    public void ByExplorersRules(string source, string folder, bool ctrl, bool shift, TabDropEffect expected) =>
        Assert.Equal(expected, TabDrop.Decide([source], folder, ctrl, shift));

    [Fact]
    public void MovesWhenOnlySomeAreAlreadyThereAndCopiesAMixOfDrives()
    {
        Assert.Equal(TabDropEffect.Move, TabDrop.Decide([@"C:\b\x", @"C:\a\y"], @"C:\b", false, false));
        Assert.Equal(TabDropEffect.Copy, TabDrop.Decide([@"C:\a\x", @"D:\a\y"], @"C:\b", false, false));
        Assert.Equal(TabDropEffect.None, TabDrop.Decide([], @"C:\b", false, false));
    }
}
