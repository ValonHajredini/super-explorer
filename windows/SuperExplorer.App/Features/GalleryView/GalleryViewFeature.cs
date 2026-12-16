using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.GalleryView;

/// <summary>
/// The gallery view (the Mac's V3): View ▸ Gallery (Ctrl+Shift+8), the view switch in the toolbar. A big preview of the item on
/// show with its name and "type · size", over a strip of thumbnails with the item on show in the middle.
/// </summary>
public sealed class GalleryViewFeature : Feature
{
    public const string Mode = "gallery";

    public override void Register(AppRegistry app)
    {
        // the preview pane stays as the user left it (the Mac's gallery keeps its Preview pane too): HidesPreviewPane is false
        app.Views.Add(new ViewContribution(Mode, 30, "Gallery", context => new GalleryPane(context)));
        app.Commands.Add(new Command("view.as-gallery", 24, "Gallery", context =>
        {
            if (context.Pane.ViewMode == Mode) return Task.CompletedTask;
            context.Window.Model.State.SetViewMode(context.PaneId, Mode);
            context.Window.Model.Announce(context.PaneId);
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+shift+8"),
            Menu = new MenuPlacement("View", 0),
            Checked = context => context.Pane.ViewMode == Mode,
        });
        app.TestStates.Add(new TestStateContribution("gallery", 10, GalleryPane.TestState));
    }
}
