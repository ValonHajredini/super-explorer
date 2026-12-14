using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Opening;

/// <summary>File ▸ Open (Enter, double-click): a folder is entered, a file opens in its default app. View ▸ Refresh (F5).</summary>
public sealed class OpeningFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.Commands.Add(new Command("file.open", 10, "Open", OpenAsync)
        {
            Keys = KeyChord.Parse("enter"),
            KeysNeedFileFocus = true,
            Menu = new MenuPlacement("File"),
            When = context => context.Pane.Selection.Count > 0,
        });
        app.Commands.Add(new Command("view.refresh", 90, "Refresh", context => context.Window.Model.ReloadAsync(context.PaneId))
        {
            Keys = KeyChord.Parse("f5"),
            Menu = new MenuPlacement("View", 1),
        });
    }

    private static async Task OpenAsync(CommandContext context)
    {
        var plan = OpenPlan.For(context.Selection);
        if (plan.Enter is { } folder)
        {
            await context.Window.Model.NavigateAsync(context.PaneId, folder);
            return;
        }
        foreach (var file in plan.Files)
        {
            if (await context.Window.Services.OpenFileAsync(file) is { } why)
            {
                await context.Window.TellAsync($"“{PathUtil.Name(file)}” couldn’t be opened.", why);
                return;
            }
        }
    }
}
