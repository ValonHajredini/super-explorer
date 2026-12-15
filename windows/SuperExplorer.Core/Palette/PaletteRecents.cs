using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>The command palette's two "recently used" lists, kept in settings <c>palette.json</c>.</summary>
public sealed class PaletteRecents
{
    public const int CommandLimit = 12;
    public const int FolderLimit = 20;

    /// <summary>Commands last run from the palette, most recent first.</summary>
    public IReadOnlyList<string> Commands { get; private set; }
    /// <summary>Folders last visited, most recent first.</summary>
    public IReadOnlyList<string> Folders { get; private set; }

    public PaletteRecents(IEnumerable<string>? commands = null, IEnumerable<string>? folders = null)
    {
        Commands = Unique((commands ?? []).Where(c => c.Length > 0), CommandLimit, c => c);
        Folders = Unique((folders ?? []).Where(IsAbsolute), FolderLimit, PinnedFolders.Key);
    }

    private static bool IsAbsolute(string path) =>
        path.Length >= 3 && ((char.IsAsciiLetter(path[0]) && path[1] == ':' && (path[2] == '\\' || path[2] == '/')) || path.StartsWith(@"\\", StringComparison.Ordinal));

    /// <summary>The command goes to the front.</summary>
    public void Note(string command) => Commands = new PaletteRecents([command, .. Commands], Folders).Commands;

    /// <summary>The folder goes to the front (<c>C:\a\</c> and <c>C:\a</c> are one folder). A folder in the Recycle Bin is not remembered.</summary>
    public void NoteFolder(string folder, string? testBin = null)
    {
        if (PinnedFolders.IsInRecycleBin(folder, testBin)) return;
        Folders = new PaletteRecents(Commands, [folder, .. Folders]).Folders;
    }

    /// <summary>Folders that were renamed or moved in the app follow; two that become the same one merge.</summary>
    public bool Follow(IReadOnlyList<PathMove> moves, string? testBin = null)
    {
        var next = Folders.Select(f => GroupMoves.Rebase(f, moves)).Where(f => !PinnedFolders.IsInRecycleBin(f, testBin)).ToList();
        var merged = new PaletteRecents(Commands, next).Folders;
        if (merged.SequenceEqual(Folders)) return false;
        Folders = merged;
        return true;
    }

    /// <summary>Forget these (deleted, recycled, on a disk that is gone) and everything inside them.</summary>
    public bool Forget(IEnumerable<string> gone)
    {
        var keys = gone.Select(PathUtil.Normalize).ToList();
        if (keys.Count == 0) return false;
        var kept = Folders.Where(f => !keys.Any(g => PathUtil.Same(f, g) || PathUtil.IsInside(f, g))).ToList();
        if (kept.Count == Folders.Count) return false;
        Folders = kept;
        return true;
    }

    private static List<string> Unique(IEnumerable<string> list, int limit, Func<string, string> key)
    {
        var seen = new HashSet<string>();
        var result = new List<string>();
        foreach (var item in list)
        {
            if (!seen.Add(key(item))) continue;
            result.Add(item);
            if (result.Count == limit) break;
        }
        return result;
    }

    public string ToJson() => JsonSerializer.Serialize(new { commands = Commands, folders = Folders });

    /// <summary>Whatever the file holds: a list that is missing or damaged is empty, never a reason to drop the other one.</summary>
    public static PaletteRecents FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new PaletteRecents();
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            return new PaletteRecents(Strings(root, "commands"), Strings(root, "folders"));
        }
        catch (JsonException) { return new PaletteRecents(); }
    }

    private static List<string> Strings(JsonElement root, string name) =>
        root.ValueKind == JsonValueKind.Object && root.TryGetProperty(name, out var list) && list.ValueKind == JsonValueKind.Array
            ? list.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.String).Select(e => e.GetString()!).ToList()
            : [];
}
