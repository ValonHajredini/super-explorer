using SuperExplorer.App.Extensibility;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Settings;

/// <summary>
/// File ▸ Settings… (Ctrl+,): the Settings window. This feature owns the window and the "General" page; other features add controls
/// to a page with a <see cref="SettingsSectionContribution"/> (and a page of their own with a <see cref="SettingsPageContribution"/>).
/// </summary>
public sealed class SettingsFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.Commands.Add(new Command("app.settings", 70, "Settings…", context =>
        {
            SettingsWindowHost.Show(context.Window.Services, context.Window.Registry);
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+,"),
            KeysWorkInText = true,
            Menu = new MenuPlacement("File", 7),
        });

        app.SettingsPages.Add(new SettingsPageContribution("general", 10, "General"));

        app.TestStates.Add(new TestStateContribution("settings", 10, _ => new
        {
            open = SettingsWindowHost.IsOpen,
            windowHandle = (long)SettingsWindowHost.Handle,
            pages = SettingsWindowHost.PageIds,
            page = SettingsWindowHost.Page,
        }));
        // "the app came forward" — a test's window is never activated
        app.TestCommands.Add(new TestCommandContribution("settings.e2e-came-forward", 10, (_, _) =>
        {
            SettingsWindowHost.CameForward();
            return Task.FromResult<object?>("done");
        }));
    }
}
