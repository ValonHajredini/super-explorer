namespace SuperExplorer.Core.Tests;

public class SpringLoaderTests
{
    private static readonly DateTime T0 = new(2026, 1, 1, 12, 0, 0);

    [Fact]
    public void OpensOnceWhenTheDragHasRestedLongEnough()
    {
        var spring = new SpringLoader(TimeSpan.FromMilliseconds(700));
        Assert.False(spring.Over(@"C:\a", T0));
        Assert.False(spring.Over(@"C:\a", T0.AddMilliseconds(699)));
        Assert.True(spring.Over(@"c:\A", T0.AddMilliseconds(700)));
        Assert.False(spring.Over(@"C:\a", T0.AddMilliseconds(2000))); // not again for the same rest
    }

    [Fact]
    public void MovingOnStartsTheWaitAgain()
    {
        var spring = new SpringLoader(TimeSpan.FromMilliseconds(700));
        spring.Over(@"C:\a", T0);
        Assert.False(spring.Over(@"C:\b", T0.AddMilliseconds(600)));
        Assert.False(spring.Over(@"C:\b", T0.AddMilliseconds(1200)));
        Assert.True(spring.Over(@"C:\b", T0.AddMilliseconds(1300)));
        Assert.False(spring.Over(null, T0.AddMilliseconds(1400)));
        Assert.False(spring.Over(@"C:\b", T0.AddMilliseconds(1500))); // left and came back: a new rest
        Assert.True(spring.Over(@"C:\b", T0.AddMilliseconds(2300)));
    }
}
