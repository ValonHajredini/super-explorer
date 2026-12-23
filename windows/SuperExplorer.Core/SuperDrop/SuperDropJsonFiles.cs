using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// Where the people-lane stores keep their JSON: one document per name (the Mac calls it a settings namespace). The host (Shell) writes the
/// file atomically; Core only reads and writes text, so every store is testable without a disk.
/// </summary>
public interface ISuperDropJsonFiles
{
    /// <summary>The document, or null when there is none.</summary>
    string? Read(string name);
    void Write(string name, string json);
}

/// <summary>In memory: for tests, and for a host that has nothing to persist.</summary>
public sealed class SuperDropMemoryFiles : ISuperDropJsonFiles
{
    private readonly Dictionary<string, string> _files = new();
    public int Writes { get; private set; }
    public string? Read(string name) { lock (_files) return _files.GetValueOrDefault(name); }
    public void Write(string name, string json) { lock (_files) { _files[name] = json; Writes++; } }
}

/// <summary>Small helpers for lenient reading of JSON: one bad member never costs the good ones.</summary>
internal static class SuperDropStoreJson
{
    public static JsonElement? Parse(string? json, out JsonDocument? doc)
    {
        doc = null;
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            doc = JsonDocument.Parse(json);
            return doc.RootElement;
        }
        catch (JsonException) { return null; }
    }

    public static string? Str(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    public static double? Num(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out var d) && double.IsFinite(d) ? d : null;

    public static bool? Bool(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind is JsonValueKind.True or JsonValueKind.False ? v.GetBoolean() : null;

    public static DateTimeOffset Seconds(double? value) =>
        value is { } v && Math.Abs(v) < 1e11 ? DateTimeOffset.FromUnixTimeSeconds((long)v) : DateTimeOffset.FromUnixTimeSeconds(0);

    public static long ToSeconds(DateTimeOffset date) => date.ToUnixTimeSeconds();

    public static string Write(Action<Utf8JsonWriter> body)
    {
        using var stream = new MemoryStream();
        using (var w = new Utf8JsonWriter(stream)) body(w);
        return System.Text.Encoding.UTF8.GetString(stream.ToArray());
    }
}
