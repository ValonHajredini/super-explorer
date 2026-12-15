using System.Text.Json;
using System.Text.Json.Nodes;

namespace SuperExplorer.Core;

/// <summary>
/// What the list remembers about each folder — how it is sorted and which columns it shows — and the choice that folders without
/// a memory of their own start with: the last one the user made anywhere. Kept in <c>&lt;user data&gt;\settings\list-view.json</c>.
/// Folders are told apart without regard to case, as Windows does. Not thread-safe: one thread (the UI's) owns it.
/// </summary>
public sealed class ListViewSettings
{
    /// <summary>One folder's choices; null = the user chose nothing of that sort there.</summary>
    public sealed record Choice(SortSpec? Sort = null, ListColumnLayout? Columns = null, long Stamp = 0);

    /// <summary>Folders remembered at most; past it the least recently touched go (a settings file must not grow for ever).</summary>
    public const int Capacity = 5_000;

    private readonly Dictionary<string, Choice> folders = new(PathUtil.Comparer);
    private long counter;

    public Choice LastUsed { get; private set; } = new();
    public IReadOnlyDictionary<string, Choice> Folders => folders;

    /// <summary>The sort a pane arriving in <paramref name="path"/> shows: the folder's own, else the last one chosen anywhere, else Explorer's default.</summary>
    public SortSpec SortFor(string path) => Find(path)?.Sort ?? LastUsed.Sort ?? SortSpec.Default;

    public ListColumnLayout ColumnsFor(string path) => Find(path)?.Columns ?? LastUsed.Columns ?? ListColumnLayout.Default;

    private Choice? Find(string path) => folders.GetValueOrDefault(PathUtil.Normalize(path));

    public void Remember(SortSpec sort, string path)
    {
        var key = PathUtil.Normalize(path);
        folders[key] = (Find(key) ?? new Choice()) with { Sort = sort, Stamp = ++counter };
        LastUsed = LastUsed with { Sort = sort };
        EvictIfNeeded();
    }

    public void Remember(ListColumnLayout columns, string path)
    {
        var key = PathUtil.Normalize(path);
        folders[key] = (Find(key) ?? new Choice()) with { Columns = columns, Stamp = ++counter };
        LastUsed = LastUsed with { Columns = columns };
        EvictIfNeeded();
    }

    private void EvictIfNeeded()
    {
        if (folders.Count <= Capacity) return;
        foreach (var path in folders.OrderBy(f => f.Value.Stamp).Take(folders.Count - Capacity * 9 / 10).Select(f => f.Key).ToList())
            folders.Remove(path);
    }

    /// <summary>A folder was renamed or moved: its choices — and those of the folders inside it — now belong to the new path.</summary>
    public void Rebase(string from, string to)
    {
        var old = PathUtil.Normalize(from);
        var target = PathUtil.Normalize(to);
        if (old == target) return;
        var moved = folders.Where(f => PathUtil.Same(f.Key, old) || PathUtil.IsInside(f.Key, old)).ToList();
        foreach (var (path, _) in moved) folders.Remove(path);
        foreach (var (path, choice) in moved) folders[PathUtil.Normalize(target + path[old.Length..])] = choice;
    }

    /// <summary>Several folders were moved or renamed together (innermost wins, never a chain). True when anything changed.</summary>
    public bool Rebase(IReadOnlyList<PathMove> moves)
    {
        var moved = folders.Select(f => (Old: f.Key, New: PathUtil.Normalize(PathRebase.Rebase(f.Key, moves)), Choice: f.Value)).ToList();
        if (moved.All(m => string.Equals(m.Old, m.New, StringComparison.Ordinal))) return false;
        folders.Clear();
        foreach (var (_, now, choice) in moved) folders[now] = choice;
        return true;
    }

    /// <summary>Forget a folder (deleted).</summary>
    public void Forget(string path) => folders.Remove(PathUtil.Normalize(path));

    // MARK: the file

    public string ToJson()
    {
        var all = new JsonObject();
        foreach (var (path, choice) in folders) all[path] = Write(choice);
        return new JsonObject { ["lastUsed"] = Write(LastUsed), ["folders"] = all, ["counter"] = counter }.ToJsonString();
    }

    /// <summary>
    /// Read leniently: a damaged file is an empty one, a damaged folder is left out, a column or sort key this version does not
    /// know is ignored.
    /// </summary>
    public static ListViewSettings FromJson(string? json)
    {
        var settings = new ListViewSettings();
        if (string.IsNullOrWhiteSpace(json)) return settings;
        try
        {
            if (JsonNode.Parse(json) is not JsonObject root) return settings;
            settings.LastUsed = Read(root["lastUsed"]) ?? new Choice();
            if (root["folders"] is JsonObject all)
                foreach (var (path, node) in all)
                    if (Read(node) is { } choice) settings.folders[PathUtil.Normalize(path)] = choice;
            var highest = settings.folders.Values.Select(f => f.Stamp).DefaultIfEmpty().Max();
            settings.counter = Math.Max(Number(root["counter"]) is { } c ? (long)c : 0, highest);
        }
        catch (JsonException) { }
        catch (ArgumentException) { } // the same key twice in one object
        return settings;
    }

    private static JsonObject Write(Choice choice)
    {
        var node = new JsonObject { ["stamp"] = choice.Stamp };
        if (choice.Sort is { } sort) node["sort"] = new JsonObject { ["key"] = sort.Key.ToString(), ["ascending"] = sort.Ascending };
        if (choice.Columns is { } columns)
        {
            var widths = new JsonObject();
            foreach (var (column, width) in columns.Widths) widths[column.Key()] = width;
            node["columns"] = new JsonObject
            {
                ["order"] = new JsonArray(columns.Order.Select(c => (JsonNode?)c.Key()).ToArray()),
                ["hidden"] = new JsonArray(columns.Hidden.Select(c => c.Key()).Order(StringComparer.Ordinal).Select(c => (JsonNode?)c).ToArray()),
                ["widths"] = widths,
            };
        }
        return node;
    }

    private static Choice? Read(JsonNode? node)
    {
        if (node is not JsonObject choice) return null;
        SortSpec? sort = null;
        if (choice["sort"] is JsonObject s && Text(s["key"]) is { } name && Enum.TryParse<SortKey>(name, out var key) && Enum.IsDefined(key))
            sort = new SortSpec(key, s["ascending"] is not JsonValue a || !a.TryGetValue<bool>(out var ascending) || ascending);
        ListColumnLayout? columns = null;
        if (choice["columns"] is JsonObject c)
        {
            var widths = new Dictionary<ListColumnId, double>();
            if (c["widths"] is JsonObject w)
                foreach (var (column, width) in w)
                    if (ListColumns.FromKey(column) is { } id && Number(width) is { } value) widths[id] = value;
            columns = new ListColumnLayout(Columns(c["order"]), Columns(c["hidden"]), widths);
        }
        return new Choice(sort, columns, Number(choice["stamp"]) is { } stamp ? (long)stamp : 0);
    }

    private static List<ListColumnId>? Columns(JsonNode? node) =>
        (node as JsonArray)?.Select(n => Text(n) is { } key ? ListColumns.FromKey(key) : null).OfType<ListColumnId>().ToList();

    private static string? Text(JsonNode? node) => node is JsonValue v && v.TryGetValue<string>(out var text) ? text : null;
    private static double? Number(JsonNode? node) => node is JsonValue v && v.TryGetValue<double>(out var number) ? number : null;
}

/// <summary>
/// Keeps one <see cref="ListViewSettings"/> on disk. The file is replaced in one step, off the caller's thread; the writing thread
/// keeps the process alive until the last change is on disk.
/// </summary>
public sealed class ListViewSettingsFile
{
    private readonly object gate = new();
    private readonly string path;
    private string? pending;
    private Thread? writer;

    public ListViewSettings Settings { get; }

    public ListViewSettingsFile(string userData)
    {
        path = System.IO.Path.Combine(userData, "settings", "list-view.json");
        string? json = null;
        try { if (File.Exists(path)) json = File.ReadAllText(path); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        Settings = ListViewSettings.FromJson(json);
    }

    /// <summary>Call after changing <see cref="Settings"/>.</summary>
    public void Save()
    {
        var json = Settings.ToJson();
        lock (gate)
        {
            pending = json;
            if (writer != null) return;
            writer = new Thread(Write) { IsBackground = false, Name = "SuperExplorer list settings" };
            writer.Start();
        }
    }

    /// <summary>Waits until everything saved is on disk.</summary>
    public void Flush()
    {
        Thread? running;
        lock (gate) running = writer;
        running?.Join();
    }

    private void Write()
    {
        while (true)
        {
            string json;
            lock (gate)
            {
                if (pending == null) { writer = null; return; }
                (json, pending) = (pending, null);
            }
            try
            {
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
                var temporary = path + ".tmp";
                File.WriteAllText(temporary, json);
                File.Move(temporary, path, overwrite: true);
            }
            catch (IOException) { } // a folder's sort is not worth a crash
            catch (UnauthorizedAccessException) { }
        }
    }
}
