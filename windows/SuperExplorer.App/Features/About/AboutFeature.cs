using SuperExplorer.App.Extensibility;

namespace SuperExplorer.App.Features.About;

/// <summary>Help ▸ About Super Explorer: name, version and build, the licence line and a link to the repository's licence.</summary>
public sealed class AboutFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.Commands.Add(new Command("app.about", 10, "About Super Explorer", context =>
        {
            AboutWindowHost.Show(context.Window.Services);
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("Help", 0),
        });

        app.TestStates.Add(new TestStateContribution("about", 10, _ => new
        {
            open = AboutWindowHost.IsOpen,
            windowHandle = (long)AboutWindowHost.Handle,
            name = AboutWindowHost.Info.Name,
            version = AboutWindowHost.Info.Version,
            build = AboutWindowHost.Info.Build,
            versionLine = AboutWindowHost.Info.VersionLine,
            licence = AboutWindowHost.Info.Licence,
            licenceUrl = AboutWindowHost.Info.LicenceUrl,
            copyright = AboutWindowHost.Info.Copyright,
        }));
        app.TestCommands.Add(new TestCommandContribution("about.e2e-close", 10, (_, _) =>
        {
            AboutWindowHost.CloseIfOpen();
            return Task.FromResult<object?>("done");
        }));
    }
}
