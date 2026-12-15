using SuperExplorer.App.Extensibility;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.StatusBar;

/// <summary>
/// The status bar: item count and selection on the left, the selected item's path in the middle, the drive's free space on the right
/// (before whatever else sits there: the icon-size slider stays at the far right). View ▸ Status bar (Ctrl+/) hides it.
/// </summary>
public sealed class StatusBarFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.StatusItems.Add(new StatusItemContribution("status.item-count", 10, StatusRegion.Left, w => StatusBarModel.For(w).Count));
        app.StatusItems.Add(new StatusItemContribution("status.selection", 20, StatusRegion.Left, w => StatusBarModel.For(w).Selection));
        app.StatusItems.Add(new StatusItemContribution("status.crumbs", 10, StatusRegion.Center, w => StatusBarModel.For(w).Crumbs));
        app.StatusItems.Add(new StatusItemContribution("status.volume", 10, StatusRegion.Right, w => StatusBarModel.For(w).Volume));
        app.Commands.Add(new Command("view.toggle-status-bar", 90, "Status bar", context =>
        {
            StatusBarVisibility.Toggle(context.Window.Services);
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+/"),
            KeysWorkInText = true,
            Menu = new MenuPlacement("View", 6),
            Checked = context => !StatusBarVisibility.IsHidden(context.Window.Services),
        });
        app.TestStates.Add(new TestStateContribution("status-bar.details", 11, w => StatusBarModel.For(w).Describe()));
    }
}
