using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.IconView;

/// <summary>
/// The view each folder was left in (<c>settings\folder-views.json</c>), for every registered view. It must hear of a pane's
/// change before the pane's host does, so that the host builds the folder's view and not the one before it.
/// </summary>
internal static class FolderViews
{
    private static FolderViewMemory? memory;
    private static Task saving = Task.CompletedTask;

    public static void Follow(WindowContext window)
    {
        var path = SettingsFile.PathFor(window.Services.Environment.UserData, "folder-views");
        var tracker = new FolderViewTracker(memory ??= FolderViewMemory.FromJson(SettingsFile.Read(path)));
        // the view a folder was left in follows the folder when it is renamed or moved (one registration: the id is the key)
        window.Services.FollowMoves.Register("folder-views", onMoves: (moves, _) =>
        {
            if (memory == null || !memory.Rebase(moves)) return;
            var json = memory.ToJson();
            saving = saving.ContinueWith(_ => SettingsFile.Write(path, json), TaskScheduler.Default);
        });
        window.Model.PaneChanged += id =>
        {
            if (window.Model.State.Pane(id) is not { ListsFolder: true } pane) return;
            var mode = tracker.Changed(id, pane.Path, pane.ViewMode, out var remembered);
            if (mode != pane.ViewMode && window.Registry.Views[mode] != null) window.Model.State.SetViewMode(id, mode);
            if (!remembered) return;
            var json = memory.ToJson();
            saving = saving.ContinueWith(_ => SettingsFile.Write(path, json), TaskScheduler.Default);
        };
    }
}
