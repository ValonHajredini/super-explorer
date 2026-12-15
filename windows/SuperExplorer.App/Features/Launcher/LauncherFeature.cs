using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Launcher;

/// <summary>
/// The "Open here" launcher bar: a strip above every pane's files with the apps that open the folder (Windows Terminal, VS Code,
/// Visual Studio where there is a solution, a Git client…), Alt+1…Alt+9, and the sheet that sets the apps for a folder. The rules —
/// which set applies, "show when", the default set, the sheet's draft, how the bar fits — are Core's (<c>Launcher*.cs</c>); the sets
/// are <c>settings\launcher.json</c>. Under <c>SE_E2E=1</c> nothing is ever started: a launch is written down in the test state.
/// </summary>
public sealed class LauncherFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.PaneTops.Add(new PaneTopContribution("launcher.bar", 10, pane => new LauncherBar(new LauncherController(pane))));

        for (var n = 1; n <= LauncherRules.ShortcutCount; n++)
        {
            var number = n;
            app.Commands.Add(new Command($"launcher.open{n}", 600 + n, $"Open Here in App {n}", context =>
            {
                var controller = LauncherController.Of(context.Window, context.PaneId);
                return controller?.Nth(number) is { } item ? controller.LaunchAsync(item) : Task.CompletedTask;
            })
            {
                Keys = KeyChord.Parse("alt+" + n),
                Menu = new MenuPlacement("File", 6),
                When = context => LauncherController.Of(context.Window, context.PaneId)?.Nth(number) != null,
                MenuHidden = context => LauncherController.Of(context.Window, context.PaneId)?.Nth(number) == null,
                MenuTitle = context => LauncherController.Of(context.Window, context.PaneId)?.Nth(number) is { } item
                    ? "Open Here in " + LauncherApps.NameOf(item) : $"Open Here in App {number}",
            });
        }
        app.Commands.Add(new Command("launcher.setup", 620, "Set apps for this folder…", context =>
            LauncherSetupDialog.ShowAsync(context.Window, context.Path))
        {
            Menu = new MenuPlacement("File", 6),
        });
        app.Commands.Add(new Command("launcher.add-app", 621, "Add app to the Open here bar…", context =>
            LauncherSetupDialog.ShowAsync(context.Window, context.Path, addAppFirst: true)));

        app.TestStates.Add(new TestStateContribution("launcher", 60, window =>
        {
            var store = LauncherStore.For(window.Services);
            var controller = LauncherController.Of(window, window.Model.ActivePane.Id);
            return new
            {
                sets = store.Settings.Sets.ToDictionary(s => s.Key, s => new
                {
                    inherit = s.Value.Inherit,
                    items = s.Value.Items.Select(Describe).ToList(),
                }),
                writes = store.Writes,
                detected = store.Detected,
                defaults = store.DefaultItems.Select(i => i.Id).ToList(),
                launches = store.Launches.Select(l => new { folder = l.Folder, app = l.App, command = l.Command, program = l.Program, arguments = l.Arguments, workingDirectory = l.WorkingDirectory }).ToList(),
                bar = controller == null ? null : new
                {
                    hidden = controller.IsSearching,
                    settled = controller.Settled,
                    target = controller.Target,
                    folder = controller.Folder,
                    setFolder = controller.Resolved.Folder,
                    isDefault = controller.Resolved.IsDefault,
                    inherit = controller.Resolved.Inherit,
                    origin = controller.Origin.Text,
                    originName = controller.Origin.Name,
                    refreshes = controller.Refreshes,
                    items = controller.Shown.Select((item, index) => new
                    {
                        id = item.Id, title = LauncherApps.NameOf(item), isCommand = item.IsCommand,
                        shortcut = index < LauncherRules.ShortcutCount ? "Alt+" + (index + 1) : null,
                    }).ToList(),
                    layout = controller.Bar?.Describe(),
                },
                menu = Enumerable.Range(1, LauncherRules.ShortcutCount).Select(n =>
                {
                    var command = window.Registry.Commands[$"launcher.open{n}"]!;
                    var context = window.CommandContext();
                    return new { n, title = command.MenuTitle!(context), hidden = command.MenuHidden!(context), enabled = command.IsEnabled(context) };
                }).ToList(),
                sheet = LauncherSetupDialog.Current?.Describe(),
            };
        }));
    }

    private static object Describe(LauncherItem item) => new
    {
        id = item.Id,
        kind = item.IsCommand ? "command" : "app",
        path = item.AppPath,
        appId = item.AppId,
        command = (item.Kind as LauncherCommandKind)?.Command,
        label = (item.Kind as LauncherCommandKind)?.Label,
        showWhen = item.ShowWhen.Patterns,
    };
}
