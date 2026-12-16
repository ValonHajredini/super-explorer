using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>Which folder a new window or tab opens on.</summary>
public enum NewWindowFolder { Current, Home, Folder }

/// <summary>
/// The choices in Settings (<c>settings\preferences.json</c>). A field that cannot be read is its default, and every default is what the
/// app did before the setting existed: new windows and tabs on the current folder, the view of the tab they come from, hidden files
/// off, extensions shown, every sidebar section on.
/// </summary>
public sealed record AppPreferences
{
    public const string FileName = "preferences";

    public NewWindowFolder NewWindows { get; init; } = NewWindowFolder.Current;
    /// <summary>The chosen folder (used when <see cref="NewWindows"/> is <see cref="NewWindowFolder.Folder"/>).</summary>
    public string? Folder { get; init; }
    /// <summary>The id of the view new tabs start in; null = the view of the tab they come from.</summary>
    public string? DefaultView { get; init; }
    public bool ShowHidden { get; init; }
    public bool ShowExtensions { get; init; } = true;
    /// <summary>Ids of the sidebar sections the user switched off.</summary>
    public IReadOnlyList<string> HiddenSections { get; init; } = [];

    public bool ShowsSection(string id) => !HiddenSections.Contains(id, StringComparer.Ordinal);

    public AppPreferences WithSection(string id, bool shown)
    {
        var rest = HiddenSections.Where(s => s != id);
        return this with { HiddenSections = (shown ? rest : rest.Append(id)).Order(StringComparer.Ordinal).ToList() };
    }

    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true };

    public string ToJson() => JsonSerializer.Serialize(new Dictionary<string, object?>
    {
        ["newWindows"] = NewWindows.ToString().ToLowerInvariant(),
        ["folder"] = Folder,
        ["defaultView"] = DefaultView,
        ["showHidden"] = ShowHidden,
        ["showExtensions"] = ShowExtensions,
        ["hiddenSections"] = HiddenSections,
    }, Options);

    /// <summary>Reads leniently: damaged text, or a field of the wrong kind, gives that field's default and no more.</summary>
    public static AppPreferences FromJson(string? json)
    {
        var result = new AppPreferences();
        if (string.IsNullOrWhiteSpace(json)) return result;
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return result;
            JsonElement? Get(string name)
            {
                foreach (var property in root.EnumerateObject())
                    if (string.Equals(property.Name, name, StringComparison.OrdinalIgnoreCase)) return property.Value;
                return null;
            }
            bool? Bool(string name) => Get(name) is { ValueKind: JsonValueKind.True or JsonValueKind.False } v ? v.GetBoolean() : null;
            string? Text(string name) => Get(name) is { ValueKind: JsonValueKind.String } v && v.GetString() is { Length: > 0 } t ? t : null;

            var mode = Text("newWindows")?.ToLowerInvariant() switch
            {
                "current" => NewWindowFolder.Current,
                "home" => NewWindowFolder.Home,
                "folder" => NewWindowFolder.Folder,
                _ => NewWindowFolder.Current,
            };
            var sections = Get("hiddenSections") is { ValueKind: JsonValueKind.Array } list
                ? list.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.String).Select(e => e.GetString()!).Distinct().Order(StringComparer.Ordinal).ToList()
                : [];
            return result with
            {
                NewWindows = mode,
                Folder = Text("folder"),
                DefaultView = Text("defaultView"),
                ShowHidden = Bool("showHidden") ?? false,
                ShowExtensions = Bool("showExtensions") ?? true,
                HiddenSections = sections,
            };
        }
        catch (JsonException) { return result; }
    }
}

/// <summary>Where a new window or tab goes, and what to say when the chosen folder is gone.</summary>
public static class NewWindowRules
{
    public const string GoneNotice = "The folder chosen for new windows and tabs is gone, so this one opened on the current folder.";

    /// <summary>The folder to open, and a short notice when the choice could not be kept. Needs the disk only through <paramref name="exists"/>.</summary>
    public static (string Path, string? Notice) Resolve(AppPreferences preferences, string current, string home, Func<string, bool> exists) =>
        preferences.NewWindows switch
        {
            NewWindowFolder.Home => (home, null),
            NewWindowFolder.Folder when preferences.Folder is { } chosen =>
                exists(chosen) ? (PathUtil.Normalize(chosen), null) : (current, GoneNotice),
            _ => (current, null),
        };
}

/// <summary>The name of a file as a list or the icons write it.</summary>
public static class NameDisplay
{
    /// <summary>Read by the views; the app's preferences set it. Process-wide, as the preference is.</summary>
    public static volatile bool ShowExtensions = true;

    /// <summary>A folder, or a name that would be left empty (".gitignore"), always shows whole.</summary>
    public static string Shown(string name, bool isDirectory, bool showExtensions)
    {
        if (showExtensions || isDirectory) return name;
        var dot = name.LastIndexOf('.');
        return dot <= 0 || dot == name.Length - 1 ? name : name[..dot];
    }

    public static string Shown(FileEntry entry) => Shown(entry.Name, entry.IsDirectory, ShowExtensions);
}

/// <summary>"Start at sign-in": a per-user startup entry. A failure is a sentence, never a throw.</summary>
public interface IStartupRegistration
{
    bool IsEnabled();
    /// <summary>Switches it; null when done, else why not.</summary>
    string? Set(bool on, string command);
}

/// <summary>The stand-in for the real "Run" key: a file. Used by tests and by every <c>SE_E2E=1</c> run.</summary>
public sealed class FileStartupRegistration(string file) : IStartupRegistration
{
    public bool IsEnabled() => Read() != null;

    public string? Set(bool on, string command)
    {
        try
        {
            if (on)
            {
                Directory.CreateDirectory(Path.GetDirectoryName(file)!);
                File.WriteAllText(file, JsonSerializer.Serialize(new { command }));
            }
            else File.Delete(file);
            return null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return "The startup entry could not be changed: " + e.Message; }
    }

    /// <summary>The command the entry holds, null when there is none.</summary>
    public string? Read()
    {
        try
        {
            if (!File.Exists(file)) return null;
            using var document = JsonDocument.Parse(File.ReadAllText(file));
            return document.RootElement.TryGetProperty("command", out var c) ? c.GetString() : null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return null; }
    }
}
