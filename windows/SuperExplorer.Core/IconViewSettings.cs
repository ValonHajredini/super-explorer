using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>What the icon view remembers between launches (<c>settings\icon-view.json</c>): one icon size for the whole app.</summary>
public sealed record IconViewSettings(double IconSize = IconGridMetrics.DefaultIconSize)
{
    public string ToJson() => JsonSerializer.Serialize(this with { IconSize = IconGridMetrics.Clamp(IconSize) });

    public static IconViewSettings FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new IconViewSettings();
        try
        {
            var read = JsonSerializer.Deserialize<IconViewSettings>(json);
            return new IconViewSettings(IconGridMetrics.Clamp(read?.IconSize ?? double.NaN));
        }
        catch (JsonException) { return new IconViewSettings(); }
    }
}

/// <summary>Reads and writes one small settings file; it is replaced in one step. A failure loses a setting, never the app.</summary>
public static class SettingsFile
{
    public static string PathFor(string userData, string name) => System.IO.Path.Combine(userData, "settings", name + ".json");

    public static string? Read(string path)
    {
        try { return File.Exists(path) ? File.ReadAllText(path) : null; }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    public static void Write(string path, string json)
    {
        try
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
            var temporary = path + ".tmp";
            File.WriteAllText(temporary, json);
            File.Move(temporary, path, overwrite: true);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
