using SuperExplorer.Core;
using Xunit;

namespace SuperExplorer.Core.Tests;

/// <summary>The column view's rules, ported from the Mac's ColumnLayoutTests.</summary>
public class ColumnLayoutTests
{
    private static string[] Paths(IEnumerable<string> p) => p.ToArray();

    [Fact]
    public void TheRootStaysWhilePathIsInsideIt()
    {
        Assert.Equal(@"C:\a", ColumnLayout.Root(@"C:\a", @"C:\a"));
        Assert.Equal(@"C:\a", ColumnLayout.Root(@"C:\a", @"C:\a\b\c"));
        Assert.Equal(@"C:\A", ColumnLayout.Root(@"c:\A", @"C:\a\b")); // case is kept, never compared
    }

    [Fact]
    public void APathOutsideTheRootStartsOver()
    {
        Assert.Equal(@"C:\a", ColumnLayout.Root(@"C:\a\b", @"C:\a")); // up past the first column
        Assert.Equal(@"C:\other\x", ColumnLayout.Root(@"C:\a", @"C:\other\x"));
        Assert.Equal(@"C:\a\bb", ColumnLayout.Root(@"C:\a\b", @"C:\a\bb")); // a name that merely starts the same is not inside
        Assert.Equal(@"C:\a\b", ColumnLayout.Root(null, @"C:\a\b"));
        Assert.Equal(@"D:\x", ColumnLayout.Root(@"C:\a", @"D:\x"));
    }

    [Fact]
    public void FoldersRunFromTheRootDownToThePath()
    {
        Assert.Equal([@"C:\p"], ColumnLayout.Folders(@"C:\p", @"C:\p"));
        Assert.Equal([@"C:\p", @"C:\p\api", @"C:\p\api\src"], ColumnLayout.Folders(@"C:\p", @"C:\p\api\src"));
        Assert.Equal([@"C:\", @"C:\Users", @"C:\Users\x"], ColumnLayout.Folders(@"C:\", @"C:\Users\x"));
        Assert.Equal([@"C:\p"], ColumnLayout.Folders(@"C:\p\api", @"C:\p")); // outside: start over
    }

    [Fact]
    public void APlanSelectsTheNextFolderInEveryColumnAndThePanesSelectionInTheLast()
    {
        var plan = ColumnPlan.Make(@"C:\p", @"C:\p\api\src", [@"C:\p\api\src\a.ts"], selectionIsFolder: false);
        Assert.Equal([@"C:\p", @"C:\p\api", @"C:\p\api\src"], plan.Columns.Select(c => c.Folder));
        Assert.Equal([@"C:\p\api"], plan.Columns[0].Selected);
        Assert.Equal([@"C:\p\api\src"], plan.Columns[1].Selected);
        Assert.Equal([@"C:\p\api\src\a.ts"], plan.Columns[2].Selected);
    }

    [Fact]
    public void ASelectedFolderIsShownAsOneMoreColumnWithNothingSelected()
    {
        var plan = ColumnPlan.Make(@"C:\p", @"C:\p", [@"C:\p\api"], selectionIsFolder: true);
        Assert.Equal([@"C:\p", @"C:\p\api"], plan.Columns.Select(c => c.Folder));
        Assert.Equal([@"C:\p\api"], plan.Columns[0].Selected);
        Assert.Empty(plan.Columns[1].Selected);
    }

    [Fact]
    public void SeveralSelectedFoldersShowNoColumnForThem()
    {
        var plan = ColumnPlan.Make(@"C:\p", @"C:\p", [@"C:\p\a", @"C:\p\b"], selectionIsFolder: true);
        Assert.Equal([@"C:\p"], plan.Columns.Select(c => c.Folder));
    }

    [Fact]
    public void NothingSelectedIsOneColumnWithNothingSelected()
    {
        var plan = ColumnPlan.Make(@"C:\p", @"C:\p", [], selectionIsFolder: false);
        Assert.Single(plan.Columns);
        Assert.Equal(@"C:\p", plan.Columns[0].Folder);
        Assert.Empty(plan.Columns[0].Selected);
    }

    [Fact]
    public void ThePaneIsInTheFolderOfTheDeepestColumnThatHasASelection()
    {
        var plan = ColumnPlan.Make(@"C:\p", @"C:\p\api", [@"C:\p\api\x.txt"], selectionIsFolder: false);
        var target = plan.PaneTarget;
        Assert.Equal(@"C:\p\api", target.Path);
        Assert.Equal([@"C:\p\api\x.txt"], target.Selection);
    }

    [Fact]
    public void ASelectedFolderMeansThePaneIsInItsParent()
    {
        // the folder is highlighted, its contents are the next column; the pane stays in the parent until you go in
        var plan = ColumnPlan.Make(@"C:\p", @"C:\p", [@"C:\p\api"], selectionIsFolder: true);
        Assert.Equal(@"C:\p", plan.PaneTarget.Path);
        Assert.Equal([@"C:\p\api"], plan.PaneTarget.Selection);
    }

    [Fact]
    public void NothingSelectedMeansTheLastFolder()
    {
        var plan = new ColumnPlan([new ColumnPlan.Column(@"C:\p")]);
        Assert.Equal(@"C:\p", plan.PaneTarget.Path);
        Assert.Empty(plan.PaneTarget.Selection);
    }

    [Fact]
    public void OpeningAFolderLooksLikeSelectingIt()
    {
        var opened = ColumnPlan.Make(@"C:\p", @"C:\p\api", [], selectionIsFolder: false);
        var selected = ColumnPlan.Make(@"C:\p", @"C:\p", [@"C:\p\api"], selectionIsFolder: true);
        Assert.True(opened.Matches(selected));
    }

    [Fact]
    public void PlansMatchIgnoringTheOrderOfASelection()
    {
        var a = new ColumnPlan([new ColumnPlan.Column(@"C:\p", [@"C:\p\a", @"C:\p\b"])]);
        var b = new ColumnPlan([new ColumnPlan.Column(@"C:\p", [@"C:\p\b", @"C:\p\a"])]);
        Assert.True(a.Matches(b));
        Assert.False(a.Matches(new ColumnPlan([new ColumnPlan.Column(@"C:\p", [@"C:\p\a"])])));
    }

    [Fact]
    public void TheCommonPrefixCountsColumnsThatListTheSameFolder()
    {
        var a = new ColumnPlan([new(@"C:\p"), new(@"C:\p\x"), new(@"C:\p\x\y")]);
        var b = new ColumnPlan([new(@"C:\p"), new(@"C:\p\x"), new(@"C:\p\z")]);
        Assert.Equal(2, a.CommonPrefix(b));
        Assert.Equal(0, a.CommonPrefix(new ColumnPlan([new(@"C:\q")])));
    }

    [Fact]
    public void WidthsAreRememberedByDepthAndDeeperColumnsUseTheLastOne()
    {
        var widths = new ColumnWidths();
        Assert.Equal(ColumnWidths.Standard, widths.WidthAt(0));
        widths = widths.Record([260, 300]);
        Assert.Equal(260, widths.WidthAt(0));
        Assert.Equal(300, widths.WidthAt(1));
        Assert.Equal(300, widths.WidthAt(5));
    }

    [Fact]
    public void ANarrowerBrowserKeepsTheDeeperWidths()
    {
        var widths = new ColumnWidths([200, 210, 220]).Record([240]);
        Assert.Equal([240d, 210, 220], widths.Widths);
    }

    [Fact]
    public void WidthsAreClamped()
    {
        var widths = new ColumnWidths().Record([10, 5000, double.NaN]);
        Assert.Equal([ColumnWidths.Minimum, ColumnWidths.Maximum, ColumnWidths.Standard], widths.Widths);
    }

    [Fact]
    public void WidthsRoundTripThroughJson()
    {
        var widths = new ColumnWidths([250, 180]);
        Assert.Equal(widths, ColumnWidths.FromJson(widths.ToJson()));
        Assert.Equal(new ColumnWidths(), ColumnWidths.FromJson("{not json"));
    }
}
