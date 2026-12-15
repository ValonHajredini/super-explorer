using Microsoft.UI.Dispatching;
using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Palette;

/// <summary>
/// The palette's two "recently used" lists (<c>settings\palette.json</c>), one for the whole app. UI thread. The folders follow a
/// rename or move made in the app and forget what was recycled or deleted (the file journal says so).
/// </summary>
internal sealed class PaletteStore
{
    private static PaletteStore? shared;
    public static PaletteStore For(AppServices services) => shared ??= new PaletteStore(services);

    private readonly AppServices services;
    private readonly string path;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();

    private PaletteStore(AppServices services)
    {
        this.services = services;
        path = SettingsText.PathFor(services.Environment.UserData, "palette");
        Recents = PaletteRecents.FromJson(SettingsText.Read(path));
        services.Journal.Recorded += entry => queue.TryEnqueue(() => Followed(entry));
    }

    public PaletteRecents Recents { get; }
    /// <summary>What was run from the palette, in order (test state).</summary>
    public List<string> Ran { get; } = [];
    /// <summary>How often it was opened (test state).</summary>
    public int Opened { get; set; }

    public void NoteCommand(string id)
    {
        Ran.Add("command:" + id);
        Recents.Note(id);
        Save();
    }

    public void NoteFolderRun(string folder) => Ran.Add("folder:" + folder);
    public void NoteTabRun(string id) => Ran.Add("tab:" + id);

    /// <summary>A folder a pane arrived in.</summary>
    public void NoteFolder(string folder)
    {
        var before = Recents.Folders;
        Recents.NoteFolder(folder, services.TestRecycleBin);
        if (!before.SequenceEqual(Recents.Folders)) Save();
    }

    public void Forget(IEnumerable<string> gone)
    {
        if (Recents.Forget(gone)) Save();
    }

    private void Followed(JournalEntry entry)
    {
        switch (entry.Op)
        {
            case JournalOp.Move or JournalOp.Rename:
                var moves = entry.Items.Where(i => i.From != null && i.To != null).Select(i => new PathMove(i.From!, i.To!)).ToList();
                if (moves.Count > 0 && Recents.Follow(moves, services.TestRecycleBin)) Save();
                break;
            case JournalOp.Recycle or JournalOp.Delete:
                Forget(entry.Items.Where(i => i.From != null).Select(i => i.From!));
                break;
        }
    }

    private void Save() => SettingsText.Write(path, Recents.ToJson());
}
