namespace SuperExplorer.E2EKit;

/// <summary>
/// A throwaway folder tree under the Public folder (<c>se-fixture-&lt;id&gt;</c>): the only folders a test ever shows or touches. Not the
/// temp folder: the address bar shows the whole path, and a screenshot must name no account.
/// Dispose it (or call <see cref="Delete"/>) when the test is over.
/// </summary>
public sealed class Fixture : IDisposable
{
    public string Path { get; }

    private Fixture(string path) => Path = path;

    /// <summary>What a relative path of <see cref="Make"/> holds.</summary>
    public abstract record Item
    {
        public sealed record Folder : Item;
        public sealed record Text(string Content) : Item;
        public sealed record Sized(int Bytes) : Item;

        public static implicit operator Item(string content) => new Text(content);
    }

    public static Item Dir => new Item.Folder();
    public static Item Bytes(int count) => new Item.Sized(count);

    /// <summary>Makes a fixture: every key is a path below it ("Alpha/inner.txt"), every value a folder, a text or a file of N bytes.</summary>
    public static Fixture Make(IReadOnlyDictionary<string, Item>? items = null, string prefix = "se-fixture")
    {
        var parent = Environment.GetEnvironmentVariable("PUBLIC") ?? System.IO.Path.GetTempPath();
        var root = System.IO.Path.Combine(parent.TrimEnd('\\'), $"{prefix}-{Guid.NewGuid():N}"[..(prefix.Length + 9)]);
        Directory.CreateDirectory(root);
        var fixture = new Fixture(root);
        foreach (var (relative, item) in items ?? new Dictionary<string, Item>())
        {
            switch (item)
            {
                case Item.Folder: fixture.MakeFolder(relative); break;
                case Item.Text text: fixture.Write(relative, text.Content); break;
                case Item.Sized sized: fixture.Write(relative, new byte[sized.Bytes]); break;
            }
        }
        return fixture;
    }

    /// <summary>A home folder for <c>SE_HOME</c>: Desktop, Documents and Downloads, all empty.</summary>
    public static Fixture MakeHome() =>
        Make(new Dictionary<string, Item> { ["Desktop"] = Dir, ["Documents"] = Dir, ["Downloads"] = Dir }, prefix: "se-home");

    /// <summary>The absolute path of something below the fixture ("Beta/b.md").</summary>
    public string At(string relative) => System.IO.Path.Combine(Path, relative.Replace('/', '\\'));

    public void MakeFolder(string relative) => Directory.CreateDirectory(At(relative));

    public void Write(string relative, string text)
    {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(At(relative))!);
        File.WriteAllText(At(relative), text);
    }

    public void Write(string relative, byte[] bytes)
    {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(At(relative))!);
        File.WriteAllBytes(At(relative), bytes);
    }

    /// <summary>Sets the hidden (and, if asked, system) attribute: what "hidden" means on Windows.</summary>
    public void Hide(string relative, bool system = false)
    {
        var attributes = File.GetAttributes(At(relative)) | FileAttributes.Hidden;
        if (system) attributes |= FileAttributes.System;
        File.SetAttributes(At(relative), attributes);
    }

    public void Delete()
    {
        if (!Directory.Exists(Path)) return;
        try
        {
            // hidden / read-only attributes would make the delete fail
            foreach (var entry in new DirectoryInfo(Path).EnumerateFileSystemInfos("*", SearchOption.AllDirectories))
                entry.Attributes = FileAttributes.Normal;
            Directory.Delete(Path, recursive: true);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    public void Dispose() => Delete();
}
