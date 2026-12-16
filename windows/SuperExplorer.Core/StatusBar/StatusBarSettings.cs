using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>Whether the status bar is hidden, one choice for every window (<c>settings\status-bar.json</c>).</summary>
public sealed record StatusBarSettings(bool Hidden = false)
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    public string ToJson() => JsonSerializer.Serialize(this, Json);

    public static StatusBarSettings FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new();
        try { return JsonSerializer.Deserialize<StatusBarSettings>(json, Json) ?? new(); }
        catch (JsonException) { return new(); }
    }
}
