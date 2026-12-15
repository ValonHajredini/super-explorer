using System.Text.Json;

namespace SuperExplorer.Core;

// The launcher's data (w_23, the port of LB1): which apps (and commands) the "Open here" bar offers for a folder, and when.
// A pure value model with the on-disk JSON shape — settings\launcher.json = { sets: { "<folder path>": { items, inherit } } }.
// The default set is derived from the apps that are installed and never saved.

/// <summary>When an item is offered in the bar: everywhere, or only where the target folder holds a name matching one of the globs.</summary>
public sealed class LauncherShowWhen : IEquatable<LauncherShowWhen>
{
    public static readonly LauncherShowWhen Always = new(null);

    /// <summary>The globs (<c>*</c> any run, <c>?</c> one character; the whole name, case-insensitive); null = always.</summary>
    public IReadOnlyList<string>? Patterns { get; }

    private LauncherShowWhen(IReadOnlyList<string>? patterns) => Patterns = patterns;

    public static LauncherShowWhen Has(IEnumerable<string> patterns) => new(patterns.ToList());

    public bool IsAlways => Patterns == null;

    /// <summary>Does the condition hold for a folder holding <paramref name="names"/>?</summary>
    public bool Holds(IEnumerable<string> names) => Patterns == null || LauncherGlob.AnyMatch(Patterns, names);

    /// <summary>Does it hold when <paramref name="matched"/> are the patterns (as written) the folder's names matched?</summary>
    public bool Holds(IReadOnlySet<string> matched) => Patterns == null || Patterns.Any(matched.Contains);

    /// <summary>The custom pattern field's text: alternatives separated by commas.</summary>
    public string PatternText => Patterns == null ? "" : string.Join(", ", Patterns);

    /// <summary>A custom pattern field's text as a condition: <c>*.csproj, *.sln</c> = either. Nothing typed matches nothing.</summary>
    public static LauncherShowWhen Custom(string text)
    {
        var parts = text.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries).ToList();
        return Has(parts.Count == 0 ? [""] : parts);
    }

    /// <summary>A custom condition with nothing typed matches nothing: the sheet refuses to save it.</summary>
    public bool IsBlankPattern => Patterns != null && Patterns.All(p => string.IsNullOrWhiteSpace(p));

    public enum ChoiceKind { Always, Preset, Custom }

    /// <summary>What the "Show when" pop-up shows for this condition.</summary>
    public (ChoiceKind Kind, LauncherWhenPreset? Preset) Choice
    {
        get
        {
            if (Patterns == null) return (ChoiceKind.Always, null);
            var preset = LauncherWhenPreset.All.FirstOrDefault(p => p.Patterns.SequenceEqual(Patterns, StringComparer.Ordinal));
            return preset != null ? (ChoiceKind.Preset, preset) : (ChoiceKind.Custom, null);
        }
    }

    /// <summary>The condition a pop-up choice stands for; "Custom pattern…" keeps what the item already had.</summary>
    public static LauncherShowWhen From(ChoiceKind kind, LauncherWhenPreset? preset, LauncherShowWhen previous) => kind switch
    {
        ChoiceKind.Always => Always,
        ChoiceKind.Preset => Has(preset!.Patterns),
        _ => previous.Patterns != null && previous.Choice.Kind == ChoiceKind.Custom ? previous : Has([""]),
    };

    /// <summary>Words for a tooltip: "Always", "Has a Visual Studio project or solution", "Has *.go".</summary>
    public string Summary => Choice switch
    {
        (ChoiceKind.Always, _) => "Always",
        (ChoiceKind.Preset, var preset) => preset!.Title,
        _ => "Has " + (PatternText.Length == 0 ? "…" : PatternText),
    };

    public bool Equals(LauncherShowWhen? other) =>
        other != null && (Patterns == null ? other.Patterns == null : other.Patterns != null && Patterns.SequenceEqual(other.Patterns, StringComparer.Ordinal));

    public override bool Equals(object? obj) => Equals(obj as LauncherShowWhen);
    public override int GetHashCode() => Patterns == null ? 0 : Patterns.Aggregate(17, (h, p) => HashCode.Combine(h, p));
}

public abstract record LauncherItemKind;

/// <summary>An app: <see cref="Path"/> is its program; <see cref="AppId"/> is the id of a known app (so it is launched the way that app wants).</summary>
public sealed record LauncherAppKind(string Path, string? AppId) : LauncherItemKind;

/// <summary>A command line (the user's own text) run in the folder; <see cref="Label"/> is the button's text (blank = the command itself).</summary>
public sealed record LauncherCommandKind(string Label, string Command) : LauncherItemKind;

/// <summary>One entry of a launcher set.</summary>
public sealed record LauncherItem(string Id, LauncherItemKind Kind, LauncherShowWhen ShowWhen)
{
    public static string NewId() => Guid.NewGuid().ToString("N");

    public static LauncherItem App(string path, string? appId = null, LauncherShowWhen? showWhen = null, string? id = null) =>
        new(id ?? NewId(), new LauncherAppKind(path, appId), showWhen ?? LauncherShowWhen.Always);

    public static LauncherItem Command(string command, string label = "", LauncherShowWhen? showWhen = null, string? id = null) =>
        new(id ?? NewId(), new LauncherCommandKind(label, command), showWhen ?? LauncherShowWhen.Always);

    public bool IsCommand => Kind is LauncherCommandKind;
    public string? AppPath => (Kind as LauncherAppKind)?.Path;
    public string? AppId => (Kind as LauncherAppKind)?.AppId;

    /// <summary>The button text of a command: its label, else the command itself. Null for an app.</summary>
    public string? CommandTitle => Kind is LauncherCommandKind c ? (string.IsNullOrWhiteSpace(c.Label) ? c.Command.Trim() : c.Label.Trim()) : null;

    /// <summary>The same item with a fresh id (a sheet's "Custom" starts from a copy of what the folder used before).</summary>
    public LauncherItem Cloned() => this with { Id = NewId() };
}

/// <summary>One folder's own set of items, in display order (Alt+1 is the first shown).</summary>
public sealed record LauncherSet(IReadOnlyList<LauncherItem> Items, bool Inherit = true);

/// <summary>The saved sets, keyed by the folder's normalised path (compared without regard to case). The default set is not in here.</summary>
public sealed class LauncherSettings
{
    public const string FileName = "launcher";

    public IReadOnlyDictionary<string, LauncherSet> Sets { get; }

    public LauncherSettings(IEnumerable<KeyValuePair<string, LauncherSet>>? sets = null)
    {
        var map = new Dictionary<string, LauncherSet>(PathUtil.Comparer);
        foreach (var (folder, set) in sets ?? []) map[LauncherKey.Normalize(folder)] = set;
        Sets = map;
    }

    /// <summary>These settings with the folder's set replaced (null = removed).</summary>
    public LauncherSettings With(string folder, LauncherSet? set)
    {
        var map = new Dictionary<string, LauncherSet>(Sets, PathUtil.Comparer);
        var key = LauncherKey.Normalize(folder);
        if (set == null) map.Remove(key);
        else map[key] = set;
        return new LauncherSettings(map);
    }

    /// <summary>Folders moved or renamed: the sets kept for them (and for the folders inside) follow. The same object when nothing moved.</summary>
    public LauncherSettings Rebase(IReadOnlyList<PathMove> moves)
    {
        var map = new Dictionary<string, LauncherSet>(PathUtil.Comparer);
        var changed = false;
        foreach (var (folder, set) in Sets)
        {
            var now = LauncherKey.Normalize(PathRebase.Rebase(folder, moves));
            changed |= !string.Equals(now, folder, StringComparison.Ordinal);
            map[now] = set;
        }
        return changed ? new LauncherSettings(map) : this;
    }

    public LauncherSettings WithAll(IReadOnlyDictionary<string, LauncherSet> sets) => new(sets);

    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true };

    public string ToJson()
    {
        var sets = new SortedDictionary<string, object>(StringComparer.OrdinalIgnoreCase);
        foreach (var (folder, set) in Sets)
            sets[folder] = new Dictionary<string, object?>
            {
                ["inherit"] = set.Inherit,
                ["items"] = set.Items.Select(ItemJson).ToList(),
            };
        return JsonSerializer.Serialize(new Dictionary<string, object?> { ["sets"] = sets }, Options);
    }

    private static Dictionary<string, object?> ItemJson(LauncherItem item)
    {
        var json = new Dictionary<string, object?> { ["id"] = item.Id };
        switch (item.Kind)
        {
            case LauncherAppKind app:
                json["kind"] = "app";
                json["appPath"] = app.Path;
                if (app.AppId != null) json["appId"] = app.AppId;
                break;
            case LauncherCommandKind command:
                json["kind"] = "command";
                json["label"] = command.Label;
                json["command"] = command.Command;
                break;
        }
        json["showWhen"] = item.ShowWhen.Patterns == null
            ? new Dictionary<string, object?> { ["type"] = "always" }
            : new Dictionary<string, object?> { ["type"] = "has", ["patterns"] = item.ShowWhen.Patterns };
        return json;
    }

    /// <summary>Reads leniently: a damaged item is dropped, a damaged set is dropped, the rest stays; ids are made unique within a set.</summary>
    public static LauncherSettings FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new LauncherSettings();
        try
        {
            using var document = JsonDocument.Parse(json);
            if (document.RootElement.ValueKind != JsonValueKind.Object
                || !document.RootElement.TryGetProperty("sets", out var sets) || sets.ValueKind != JsonValueKind.Object)
                return new LauncherSettings();
            var read = new List<KeyValuePair<string, LauncherSet>>();
            foreach (var entry in sets.EnumerateObject())
            {
                if (entry.Value.ValueKind != JsonValueKind.Object || PathUtil.RootOf(entry.Name).Length == 0) continue;
                var items = new List<LauncherItem>();
                var seen = new HashSet<string>(StringComparer.Ordinal);
                if (entry.Value.TryGetProperty("items", out var list) && list.ValueKind == JsonValueKind.Array)
                    foreach (var element in list.EnumerateArray())
                    {
                        if (ReadItem(element) is not { } item) continue;
                        var id = item.Id;
                        for (var n = 2; !seen.Add(id); n++) id = item.Id + "-" + n;
                        items.Add(item with { Id = id });
                    }
                var inherit = !(entry.Value.TryGetProperty("inherit", out var flag) && flag.ValueKind == JsonValueKind.False);
                read.Add(new(entry.Name, new LauncherSet(items, inherit)));
            }
            return new LauncherSettings(read);
        }
        catch (JsonException) { return new LauncherSettings(); }
    }

    private static LauncherItem? ReadItem(JsonElement element)
    {
        if (element.ValueKind != JsonValueKind.Object) return null;
        string? Text(string name) => element.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
        var id = Text("id") is { Length: > 0 } given ? given : LauncherItem.NewId();
        var showWhen = LauncherShowWhen.Always;
        if (element.TryGetProperty("showWhen", out var when) && when.ValueKind == JsonValueKind.Object
            && when.TryGetProperty("type", out var type) && type.GetString() == "has")
            showWhen = when.TryGetProperty("patterns", out var patterns) && patterns.ValueKind == JsonValueKind.Array
                ? LauncherShowWhen.Has(patterns.EnumerateArray().Where(p => p.ValueKind == JsonValueKind.String).Select(p => p.GetString()!))
                : LauncherShowWhen.Has([]);
        switch (Text("kind"))
        {
            case "app" when Text("appPath") is { Length: > 0 } path:
                return new LauncherItem(id, new LauncherAppKind(path, Text("appId")), showWhen);
            case "command" when Text("command") is { } command && !string.IsNullOrWhiteSpace(command):
                return new LauncherItem(id, new LauncherCommandKind(Text("label") ?? "", command), showWhen);
            default:
                return null;
        }
    }
}

public static class LauncherKey
{
    /// <summary>The key a folder's set is stored under: the normalised absolute path.</summary>
    public static string Normalize(string path) => PathUtil.Normalize(path);
}
