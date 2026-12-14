using System.Text.Json;

namespace SuperExplorer.Core;

/// <summary>Files that were copied, or cut (<see cref="Cut"/>: a paste moves them).</summary>
public sealed record ClipboardFiles(IReadOnlyList<string> Paths, bool Cut);

/// <summary>
/// The clipboard as file operations see it. Everything that copies, cuts or pastes goes through this — never the Windows clipboard
/// directly — so a test has a clipboard of its own.
/// </summary>
public interface IFileClipboard
{
    /// <summary>Null when there are no files on it.</summary>
    ClipboardFiles? Read();
    /// <summary>Throws <see cref="IOException"/> when the clipboard cannot be written (another program holds it).</summary>
    void Write(ClipboardFiles files);
    void Clear();
    /// <summary>Changes whenever the content does, whoever wrote it. Cheap: asked a few times a second.</summary>
    long Sequence { get; }
}

/// <summary>A clipboard inside the app: the stand-in until the file operations bring the system one.</summary>
public sealed class MemoryClipboard : IFileClipboard
{
    private ClipboardFiles? current;
    public long Sequence { get; private set; }
    public ClipboardFiles? Read() => current;
    public void Write(ClipboardFiles files) => (current, Sequence) = (files, Sequence + 1);
    public void Clear() => (current, Sequence) = (null, Sequence + 1);
}

/// <summary>A clipboard in a JSON file (<c>{"paths": [...], "cut": false}</c>): the test reads and writes it too, to play Explorer.</summary>
public sealed class FileBackedClipboard(string path) : IFileClipboard
{
    private static readonly JsonSerializerOptions Options = new(JsonSerializerDefaults.Web);

    public long Sequence
    {
        get
        {
            try { return File.Exists(path) ? File.ReadAllText(path).GetHashCode() : 0; }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return 0; }
        }
    }

    public ClipboardFiles? Read()
    {
        try
        {
            if (!File.Exists(path)) return null;
            var read = JsonSerializer.Deserialize<ClipboardFiles>(File.ReadAllText(path), Options);
            return read?.Paths is { Count: > 0 } ? read : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException) { return null; }
    }

    public void Write(ClipboardFiles files)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, JsonSerializer.Serialize(files, Options));
    }

    public void Clear() => File.Delete(path);
}
