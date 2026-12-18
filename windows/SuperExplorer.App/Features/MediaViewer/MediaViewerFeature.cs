using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.MediaViewer;

/// <summary>
/// The picture and video viewer (the Mac's X17): Enter or a double-click on a picture or a video opens it over the file area; ← → step
/// through the folder's pictures and videos (no wrap), Home / End jump, Space plays or pauses a video, Esc closes. A filmstrip keeps the
/// item on show in the middle. See <see cref="MediaSequence"/> for the list's rules.
/// </summary>
public sealed class MediaViewerFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.Overlays.Add(new OverlayContribution("viewer.host", 47, window => window.ContentArea == null ? null : new MediaViewerPanel(window).Element));

        app.Commands.Add(new Command("viewer.previous", 120, "Previous Item", Do(p => p.Step(-1)))
        {
            Keys = KeyChord.Parse("left"), Menu = new MenuPlacement("Go", 20), When = Open,
        });
        app.Commands.Add(new Command("viewer.next", 121, "Next Item", Do(p => p.Step(1)))
        {
            Keys = KeyChord.Parse("right"), Menu = new MenuPlacement("Go", 20), When = Open,
        });
        app.Commands.Add(new Command("viewer.first", 122, "First Item", Do(p => p.JumpFirst()))
        {
            Keys = KeyChord.Parse("home"), Menu = new MenuPlacement("Go", 20), When = Open,
        });
        app.Commands.Add(new Command("viewer.last", 123, "Last Item", Do(p => p.JumpLast()))
        {
            Keys = KeyChord.Parse("end"), Menu = new MenuPlacement("Go", 20), When = Open,
        });
        app.Commands.Add(new Command("viewer.play-pause", 100, "Play or Pause", Do(p => p.TogglePlay()))
        {
            Keys = KeyChord.Parse("space"), When = context => MediaViewerPanel.For(context.Window) is { IsOpen: true, VideoOnShow: true },
        });
        app.Commands.Add(new Command("viewer.close", 27, "Close Viewer", Do(p => p.Close()))
        {
            Keys = KeyChord.Parse("escape"), When = Open,
        });

        // View ▸ Open in Viewer: the selected pictures and videos (also what Enter does for them)
        app.Commands.Add(new Command("viewer.open", 125, "Open in Viewer", context =>
        {
            TryOpen(context);
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("View", 9),
            When = context => MediaViewerPanel.For(context.Window) != null && context.Selection.Any(ViewerKinds.IsViewable),
        });

        app.TestStates.Add(new TestStateContribution("viewer", 67, window => MediaViewerPanel.For(window)?.Describe() ?? new { open = false }));
    }

    private static bool Open(CommandContext context) => MediaViewerPanel.For(context.Window)?.IsOpen == true;

    private static Func<CommandContext, Task> Do(Action<MediaViewerPanel> act) => context =>
    {
        if (MediaViewerPanel.For(context.Window) is { } panel) act(panel);
        return Task.CompletedTask;
    };

    /// <summary>Opens the viewer for the selection when it is pictures and videos only; false = the caller opens the files as before.</summary>
    internal static bool TryOpen(CommandContext context)
    {
        if (MediaViewerPanel.For(context.Window) is not { } panel) return false;
        var selection = context.Selection;
        if (selection.Count == 0 || !selection.All(ViewerKinds.IsViewable)) return false;
        var entries = context.Window.Model.Entries(context.PaneId);
        panel.Open(context.PaneId, entries.Entries, selection, fixedList: context.Pane.HasOverlay);
        return true;
    }
}
