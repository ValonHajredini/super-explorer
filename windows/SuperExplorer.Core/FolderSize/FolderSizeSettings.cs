using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>Whether the details list shows folder sizes, one choice for the app (<c>settings\folder-size.json</c>). Off by default.</summary>
public sealed record FolderSizeSettings(bool ShowInList = false)
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    public string ToJson() => JsonSerializer.Serialize(this, Json);

    public static FolderSizeSettings FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new();
        try { return JsonSerializer.Deserialize<FolderSizeSettings>(json, Json) ?? new(); }
        catch (JsonException) { return new(); }
    }
}
