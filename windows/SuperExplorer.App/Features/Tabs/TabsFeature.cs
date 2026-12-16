using System.Text.Json;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Tabs;

/// <summary>File ▸ New tab (Ctrl+T), New window (Ctrl+N), Open in new tab / window, Close, Exit; View ▸ Next / Previous tab.</summary>
public sealed class TabsFeature : Feature
{
    /// <summary>"Open in new tab" on a huge selection must not make a hundred tabs.</summary>
    private const int MostAtOnce = 30;

    public override void Register(AppRegistry app)
    {
        app.Commands.Add(Window("tab.new", 1, "New tab", "ctrl+t", -2, (host, c) => _ = host.Manager.NewTabAsync(c.Window)));
        app.Commands.Add(Window("window.new", 2, "New window", "ctrl+n", -2,
            (host, c) => _ = host.Manager.NewWindowAsync(c.Window)));

        app.Commands.Add(new Command("file.open-in-new-tab", 11, "Open in new tab", c => OpenFolders(c, newWindow: false))
        {
            Keys = KeyChord.Parse("ctrl+enter"),
            KeysNeedFileFocus = true,
            Menu = new MenuPlacement("File"),
            When = HasFolder,
        });
        app.Commands.Add(new Command("file.open-in-new-window", 12, "Open in new window", c => OpenFolders(c, newWindow: true))
        {
            Menu = new MenuPlacement("File"),
            When = HasFolder,
        });

        app.Commands.Add(Window("tab.close", 80, "Close tab", "ctrl+w", 8, (host, c) => host.CloseTab(c.Window)));
        app.Commands.Add(Window("window.close", 81, "Close window", "ctrl+shift+w", 8, (host, c) => host.DispatcherQueue.TryEnqueue(() => _ = host.RequestCloseAsync())));
        app.Commands.Add(Window("app.exit", 82, "Exit", null, 8,
            (host, c) => host.DispatcherQueue.TryEnqueue(() => _ = host.Manager.ExitAsync())));

        app.Commands.Add(Window("tab.next", 70, "Next tab", "ctrl+tab", 9, (host, _) => host.Step(1), "View"));
        app.Commands.Add(Window("tab.previous", 71, "Previous tab", "ctrl+shift+tab", 9, (host, _) => host.Step(-1), "View"));

        // a test cannot drag a window by its title bar without the real mouse
        app.TestCommands.Add(new TestCommandContribution("tabs.e2e-window", 10, (context, request) =>
        {
            var window = context.Host!;
            if (request.TryGetProperty("maximized", out var maximized))
            {
                if (maximized.ValueKind == JsonValueKind.True) window.Maximize();
                else window.Restore();
            }
            if (request.TryGetProperty("width", out var width))
                window.Place(new WindowFrame(request.GetProperty("x").GetDouble(), request.GetProperty("y").GetDouble(),
                    width.GetDouble(), request.GetProperty("height").GetDouble()));
            window.NoteFrame();
            window.Manager.Changed();
            return Task.FromResult<object?>("done");
        }));
    }

    private static Command Window(
        string id, int order, string title, string? keys, int group, Action<TabWindow, CommandContext> run, string menu = "File") =>
        new(id, order, title, context =>
        {
            if (context.Window.Host is { } host) run(host, context);
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse(keys),
            KeysWorkInText = true,
            Menu = new MenuPlacement(menu, group),
        };

    private static bool HasFolder(CommandContext context) => context.Selection.Any(e => e.IsDirectory || e.IsLink);

    private static async Task OpenFolders(CommandContext context, bool newWindow)
    {
        var selection = context.Selection;
        // shortcuts to folders lead to them; reading one asks the disk
        var entries = selection.Any(e => e.IsLink)
            ? (await Task.Run(() => LinkPlan.For(selection, ShellLinks.Resolve))).Entries
            : selection;
        if (context.Window.Host is not { } host) return;
        var folders = entries.Where(e => e.IsDirectory).Select(e => e.Path).Take(MostAtOnce).ToList();
        // each new tab goes right after this one: the last first, so that they end up in the order shown
        if (newWindow)
            foreach (var folder in folders) host.Manager.OpenWindow(folder, context.Window);
        else
            foreach (var folder in Enumerable.Reverse(folders)) host.OpenTab(folder, context.Window, activate: folders.Count == 1);
    }
}
