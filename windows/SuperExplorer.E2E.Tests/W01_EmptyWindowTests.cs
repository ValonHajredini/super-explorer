using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>w_01 · Project setup: the solution builds and a window opens.</summary>
public class W01_EmptyWindowTests
{
    [Fact]
    public async Task AWindowTitledSuperExplorerOpens()
    {
        using var fixture = Fixture.Make();
        await SuperExplorerApp.WithAppAsync(fixture.Path, app =>
        {
            Assert.Contains("Super Explorer", app.WindowTitle);
            Assert.NotEmpty(app.Elements());
            app.Screenshot("w_01-window");
            return Task.CompletedTask;
        });
    }
}
