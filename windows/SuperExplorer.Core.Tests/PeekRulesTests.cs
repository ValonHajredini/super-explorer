using Xunit;

namespace SuperExplorer.Core.Tests;

public class PeekRulesTests
{
    [Theory]
    [InlineData(false, false, true, true)]
    [InlineData(true, false, true, false)]   // Space inside a word is part of the name
    [InlineData(false, true, true, false)]   // a text box being edited keeps its Space
    [InlineData(false, false, false, false)] // the keyboard is not in the file view
    public void WhenSpaceOpens(bool typing, bool editing, bool inView, bool expected) =>
        Assert.Equal(expected, PeekRules.SpaceOpens(typing, editing, inView));

    [Theory]
    [InlineData(true, false, true)]
    [InlineData(false, false, false)]
    [InlineData(true, true, false)]
    public void EscapeClosesOnlyAnOpenPeek(bool open, bool editing, bool expected) =>
        Assert.Equal(expected, PeekRules.EscapeCloses(open, editing));

    [Fact]
    public void TheWindowIsMostOfTheAreaAndNeverOutsideIt()
    {
        Assert.Equal((800.0, 480.0), PeekRules.Size(1000, 600));
        Assert.Equal((420.0, 300.0), PeekRules.Size(500, 360));   // the minimum, which still fits
        Assert.Equal((300.0, 200.0), PeekRules.Size(300, 200));   // an area smaller than the minimum: the area
        Assert.Equal((0.0, 0.0), PeekRules.Size(0, 0));
    }

    [Fact]
    public void ARendererBeatsAHandlerBeatsTheCard()
    {
        Assert.Equal(PeekSource.Renderer, PeekRules.Choose(15, true));
        Assert.Equal(PeekSource.Renderer, PeekRules.Choose(5, false));
        Assert.Equal(PeekSource.ShellHandler, PeekRules.Choose(0, true));
        Assert.Equal(PeekSource.Card, PeekRules.Choose(0, false));
    }

    [Fact]
    public void HandlerKeysGoFromTheExtensionToThePerceivedType()
    {
        var keys = PeekRules.HandlerKeys("RTF", "rtffile", "document");
        Assert.Equal(
        [
            @".rtf\shellex\{8895b1c6-b41f-4c1c-a562-0d564250836f}",
            @"rtffile\shellex\{8895b1c6-b41f-4c1c-a562-0d564250836f}",
            @"SystemFileAssociations\.rtf\shellex\{8895b1c6-b41f-4c1c-a562-0d564250836f}",
            @"SystemFileAssociations\document\shellex\{8895b1c6-b41f-4c1c-a562-0d564250836f}",
        ], keys);
        Assert.Equal(2, PeekRules.HandlerKeys(".x", null, null).Count);
        Assert.Empty(PeekRules.HandlerKeys("", "p", "t"));
    }

    [Fact]
    public void ClsidsAreOnlyTakenInTheirOwnForm()
    {
        Assert.Equal(new Guid("a42c2ccb-67d3-46fa-abe6-7d2f3488c7a3"), PeekRules.ParseClsid("{A42C2CCB-67D3-46fa-abe6-7d2f3488c7a3}"));
        Assert.Null(PeekRules.ParseClsid("a42c2ccb-67d3-46fa-abe6-7d2f3488c7a3"));
        Assert.Null(PeekRules.ParseClsid(""));
        Assert.Null(PeekRules.ParseClsid(null));
    }

    [Theory]
    [InlineData(".exe", true)]
    [InlineData("DLL", true)]
    [InlineData(".lnk", true)]
    [InlineData("", true)]
    [InlineData(".rtf", false)]
    public void ProgramsAreNeverRunToBeLookedAt(string extension, bool expected) => Assert.Equal(expected, PeekRules.NeverUsesHandler(extension));

    [Fact]
    public void TheTitleSaysWhenSeveralAreSelected()
    {
        Assert.Equal("a.txt", PeekRules.Title("a.txt", 1));
        Assert.Equal("a.txt (+2 more selected)", PeekRules.Title("a.txt", 3));
    }
}
