namespace SuperExplorer.Core.Tests;

public class WindowPlacementTests
{
    // a laptop screen (primary) and a monitor to its right; work areas, so the taskbar is already taken out
    private static readonly WindowFrame Laptop = new(0, 0, 1920, 1040);
    private static readonly WindowFrame Monitor = new(1920, -200, 2560, 1400);

    private static void Inside(WindowFrame screen, WindowFrame f)
    {
        Assert.InRange(f.X, screen.X, screen.Right - f.Width);
        Assert.InRange(f.Y, screen.Y, screen.Bottom - f.Height);
    }

    [Fact]
    public void AFrameOnAConnectedScreenStaysWhereItWas()
    {
        var saved = new WindowFrame(2100, 100, 1100, 700);
        Assert.Equal(saved, WindowPlacement.Place(saved, [Laptop, Monitor]));
    }

    [Fact]
    public void AFrameOnAnUnpluggedDisplayMovesOntoTheRemainingScreen()
    {
        var placed = WindowPlacement.Place(new WindowFrame(2500, 100, 1100, 700), [Laptop]);
        Assert.Equal(new WindowFrame(410, 170, 1100, 700), placed); // centred
    }

    [Fact]
    public void AWindowTooBigForTheScreenItMovesToIsShrunkToFit() =>
        Assert.Equal(Laptop, WindowPlacement.Place(new WindowFrame(2000, 0, 2400, 1300), [Laptop]));

    [Fact]
    public void AWindowOnlyJustReachableKeepsItsPlace()
    {
        var saved = new WindowFrame(-900, 200, 1100, 700);
        Assert.Equal(saved, WindowPlacement.Place(saved, [Laptop]));
    }

    [Fact]
    public void AWindowWhoseTopIsOffScreenIsMovedBack()
    {
        var placed = WindowPlacement.Place(new WindowFrame(100, 1600, 1100, 700), [Laptop]);
        Inside(Laptop, placed);
        // the top a little above the screen: pulled down, the rest as it was
        Assert.Equal(new WindowFrame(100, 0, 1100, 700), WindowPlacement.Place(new WindowFrame(100, -10, 1100, 700), [Laptop]));
        // the whole strip above it: nothing to take hold of
        Inside(Laptop, WindowPlacement.Place(new WindowFrame(100, -500, 1100, 700), [Laptop]));
    }

    [Fact]
    public void SeveralMovedWindowsAreCascadedNotStacked()
    {
        var saved = new WindowFrame(5000, 0, 1000, 600);
        var a = WindowPlacement.Place(saved, [Laptop], 0);
        var b = WindowPlacement.Place(saved, [Laptop], 1);
        var c = WindowPlacement.Place(saved, [Laptop], 2);
        Assert.Equal((a.X + WindowPlacement.CascadeStep, a.Y + WindowPlacement.CascadeStep), (b.X, b.Y));
        Assert.Equal(a.X + 2 * WindowPlacement.CascadeStep, c.X);
    }

    [Fact]
    public void ACascadeNeverLeavesTheScreen()
    {
        var f = new WindowFrame(100, 100, 1000, 600);
        for (var i = 0; i < 60; i++)
        {
            f = WindowPlacement.Cascaded(f, Laptop);
            Inside(Laptop, f);
        }
    }

    [Fact]
    public void NonsenseFramesAndNoScreensAreHandled()
    {
        var placed = WindowPlacement.Place(new WindowFrame(double.NaN, 0, 800, 600), [Laptop]);
        Assert.True(placed.IsUsable);
        Inside(Laptop, placed);
        Assert.True(WindowPlacement.Place(new WindowFrame(0, 0, 0, 0), [Laptop]).IsUsable);
        var saved = new WindowFrame(10, 10, 800, 600);
        Assert.Equal(saved, WindowPlacement.Place(saved, []));
    }

    [Fact]
    public void TheMinimumSizeIsRespected()
    {
        var placed = WindowPlacement.Place(new WindowFrame(100, 200, 100, 80), [Laptop]);
        Assert.Equal((640, 400), (placed.Width, placed.Height));
    }

    [Fact]
    public void ANewWindowKeepsItsSizeWhereItFitsAndShrinksOnASmallerScreen()
    {
        Assert.Equal((1100, 700), WindowPlacement.NewWindowSize(1100, 700, Laptop));
        Assert.Equal((984, 680), WindowPlacement.NewWindowSize(1100, 700, new WindowFrame(0, 0, 1024, 720)));
        Assert.Equal((600, 380), WindowPlacement.NewWindowSize(1100, 700, new WindowFrame(0, 0, 600, 380)));
    }

    [Fact]
    public void ANewWindowIsCascadedWhileThereIsRoomElseSmallerAndCentred()
    {
        var source = new WindowFrame(200, 100, 1100, 700);
        Assert.Equal(WindowPlacement.Cascaded(source, Laptop), WindowPlacement.NewWindow(source, Laptop, 1100, 700));
        Assert.Equal(new WindowFrame(410, 170, 1100, 700), WindowPlacement.NewWindow(Laptop, Laptop, 1100, 700));
        var half = new WindowFrame(0, 0, 960, 1040);
        Inside(Laptop, WindowPlacement.NewWindow(half, Laptop, 1100, 700));
        var small = new WindowFrame(0, 0, 1024, 720);
        var new_ = WindowPlacement.NewWindow(small, small, 1100, 700);
        Assert.True(new_.Width < small.Width && new_.Height < small.Height && new_.X > 0 && new_.Y > 0);
    }
}
