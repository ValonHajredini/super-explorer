using SuperExplorer.App.Extensibility;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.ShowHidden;

/// <summary>View ▸ Hidden items (Ctrl+H): files with the Hidden or System attribute come and go.</summary>
public sealed class ShowHiddenFeature : Feature
{
    public override void Register(AppRegistry app) =>
        app.Commands.Add(new Command("view.toggle-hidden", 20, "Hidden items",
            context => context.Window.Model.SetShowHiddenAsync(context.PaneId, !context.Pane.ShowHidden))
        {
            Keys = KeyChord.Parse("ctrl+h"),
            Menu = new MenuPlacement("View"),
            Checked = context => context.Pane.ShowHidden,
        });
}
