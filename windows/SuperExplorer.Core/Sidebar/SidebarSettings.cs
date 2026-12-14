using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>Which sidebar sections are collapsed (<c>settings\sidebar.json</c>).</summary>
public sealed class SidebarSettings
{
    private sealed record Stored(string[]? Collapsed);
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private readonly HashSet<string> collapsed = new(StringComparer.Ordinal);

    public IReadOnlyCollection<string> Collapsed => collapsed;
    public bool IsCollapsed(string section) => collapsed.Contains(section);
    /// <summary>True when something changed.</summary>
    public bool Set(string section, bool isCollapsed) => isCollapsed ? collapsed.Add(section) : collapsed.Remove(section);

    public string ToJson() => JsonSerializer.Serialize(new Stored(collapsed.Order(StringComparer.Ordinal).ToArray()), Json);

    public static SidebarSettings FromJson(string? json)
    {
        var settings = new SidebarSettings();
        if (string.IsNullOrWhiteSpace(json)) return settings;
        try
        {
            foreach (var id in JsonSerializer.Deserialize<Stored>(json, Json)?.Collapsed ?? [])
                if (id != null) settings.collapsed.Add(id);
        }
        catch (JsonException) { }
        return settings;
    }
}

/// <summary>A small settings file: read leniently, replaced in one step.</summary>
public static class SettingsText
{
    public static string PathFor(string userData, string name) => System.IO.Path.Combine(userData, "settings", name + ".json");

    public static string? Read(string path)
    {
        try { return File.Exists(path) ? File.ReadAllText(path) : null; }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    public static void Write(string path, string text)
    {
        try
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
            var temporary = path + ".tmp";
            File.WriteAllText(temporary, text);
            File.Move(temporary, path, overwrite: true);
        }
        catch (IOException) { } // a sidebar setting is not worth a crash
        catch (UnauthorizedAccessException) { }
    }
}
