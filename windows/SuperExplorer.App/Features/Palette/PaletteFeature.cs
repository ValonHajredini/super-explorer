using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Favorites;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Palette;

/// <summary>
/// The command palette (Go ▸ Command palette…, Ctrl+Shift+P): every command that can run now (read from the menu bar the registry
/// builds, so a new command with a menu line is there by itself), the favourites, the recent folders and the open tabs, fuzzy
/// matched. Enter runs the chosen row after the palette is closed, in the context of the pane it was opened from.
/// </summary>
public sealed class PaletteFeature : Feature
{
    public const string CommandId = "palette.open";

    public override void Register(AppRegistry app)
    {
        app.Commands.Add(new Command(CommandId, 90, "Command palette…", context => PaletteDialog.ShowAsync(context.Window, context.PaneId))
        {
            Keys = KeyChord.Parse("ctrl+shift+p"),
            KeysWorkInText = true,
            Menu = new MenuPlacement("Go", 20),
        });

        // the folders a pane visits are the palette's recent folders
        app.Overlays.Add(new OverlayContribution("palette.host", 90, window =>
        {
            Watch(window);
            return null;
        }));

        app.TestStates.Add(new TestStateContribution("palette", 95, window =>
        {
            var store = PaletteStore.For(window.Services);
            var dialog = PaletteDialog.Current is { } d && ReferenceEquals(d.Window, window) ? d.Describe() : null;
            return new
            {
                open = dialog != null,
                dialog,
                recents = new { commands = store.Recents.Commands, folders = store.Recents.Folders },
                ran = store.Ran,
                opened = store.Opened,
            };
        }));
    }

    private static void Watch(WindowContext window)
    {
        var store = PaletteStore.For(window.Services);
        var model = window.Model;
        var last = new Dictionary<PaneId, string>();
        void Note(PaneId id)
        {
            if (window.IsClosed || model.State.Pane(id) is not { } pane) return;
            if (last.TryGetValue(id, out var was) && PathUtil.Same(was, pane.Path)) return;
            last[id] = pane.Path;
            store.NoteFolder(pane.Path);
        }
        model.PaneChanged += Note;
        Note(model.ActivePane.Id);
    }

    /// <summary>The favourites as the palette lists them (a pin that cannot be found is left out).</summary>
    internal static async Task<IReadOnlyList<(string Path, string Name)>> FavoritesAsync(WindowContext window)
    {
        var store = FavoritesStore.For(window.Services);
        await store.LoadedAsync();
        return store.Folders.Items.Where(p => !store.Missing.Contains(p.Key)).Select(p => (p.Path, p.Title)).ToList();
    }
}
