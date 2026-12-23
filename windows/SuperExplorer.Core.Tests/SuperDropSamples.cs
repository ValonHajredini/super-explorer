using System.Text.Json;

namespace SuperExplorer.Core.Tests;

/// <summary>
/// Loads a file of <c>docs/superdrop/samples</c> from the repository itself (found by walking up from the test directory).
/// A missing file, or a section that holds no vectors, fails the test: a vector test must never pass by running nothing.
/// </summary>
public static class SuperDropSamples
{
    private static readonly Dictionary<string, JsonDocument> Cache = new();

    public static string Folder
    {
        get
        {
            for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
            {
                var candidate = Path.Combine(dir.FullName, "docs", "superdrop", "samples");
                if (Directory.Exists(candidate)) return candidate;
            }
            throw new FileNotFoundException("docs/superdrop/samples was not found above " + AppContext.BaseDirectory);
        }
    }

    public static JsonElement Load(string file)
    {
        lock (Cache)
        {
            if (!Cache.TryGetValue(file, out var doc))
            {
                var path = Path.Combine(Folder, file);
                if (!File.Exists(path)) throw new FileNotFoundException("The sample file is missing: " + path);
                doc = JsonDocument.Parse(File.ReadAllText(path), new JsonDocumentOptions { AllowTrailingCommas = true });
                Cache[file] = doc;
            }
            return doc.RootElement;
        }
    }

    /// <summary>The vectors of one section (an array); fails when the section is missing or empty.</summary>
    public static IReadOnlyList<JsonElement> Section(string file, string section)
    {
        var root = Load(file);
        if (!root.TryGetProperty(section, out var node)) throw new InvalidOperationException($"{file} has no section '{section}'.");
        var list = node.ValueKind == JsonValueKind.Array ? node.EnumerateArray().ToList()
            : node.ValueKind == JsonValueKind.Object ? node.EnumerateObject().Select(p => p.Value).ToList()
            : throw new InvalidOperationException($"{file} section '{section}' is not a list.");
        if (list.Count == 0) throw new InvalidOperationException($"{file} section '{section}' holds no vectors.");
        return list;
    }

    /// <summary>A section that is an object: name and value pairs; fails when missing or empty.</summary>
    public static IReadOnlyList<KeyValuePair<string, JsonElement>> Properties(string file, string section)
    {
        var root = Load(file);
        if (!root.TryGetProperty(section, out var node) || node.ValueKind != JsonValueKind.Object)
            throw new InvalidOperationException($"{file} has no object section '{section}'.");
        var list = node.EnumerateObject().Select(p => new KeyValuePair<string, JsonElement>(p.Name, p.Value)).ToList();
        if (list.Count == 0) throw new InvalidOperationException($"{file} section '{section}' holds no vectors.");
        return list;
    }

    public static byte[] Hex(string text) => Convert.FromHexString(text.Replace(" ", ""));
}
