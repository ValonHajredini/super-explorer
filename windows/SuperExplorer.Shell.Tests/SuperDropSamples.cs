using System.Text.Json;

namespace SuperExplorer.Shell.Tests;

/// <summary>The repository's own <c>docs/superdrop/samples</c> (never a copy). A missing file or an empty section FAILS a test.</summary>
internal static class SuperDropPlatformSamples
{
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

    public static JsonDocument Load(string file) => JsonDocument.Parse(File.ReadAllBytes(Path.Combine(Folder, file)));

    public static List<JsonElement> Section(JsonDocument document, string name)
    {
        var list = document.RootElement.GetProperty(name).EnumerateArray().ToList();
        Assert.True(list.Count > 0, "The section '" + name + "' holds no vectors.");
        return list;
    }
}
