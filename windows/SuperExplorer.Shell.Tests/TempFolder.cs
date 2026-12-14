namespace SuperExplorer.Shell.Tests;

/// <summary>A throwaway folder under the temp folder; removed when disposed.</summary>
public sealed class TempFolder : IDisposable
{
    public string Path { get; } = System.IO.Path.Combine(System.IO.Path.GetTempPath().TrimEnd('\\'), "se-shelltest-" + Guid.NewGuid().ToString("N")[..8]);

    public TempFolder() => Directory.CreateDirectory(Path);

    public string At(string relative) => System.IO.Path.Combine(Path, relative);

    public string File(string relative, string text = "x")
    {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(At(relative))!);
        System.IO.File.WriteAllText(At(relative), text);
        return At(relative);
    }

    public string Folder(string relative) => Directory.CreateDirectory(At(relative)).FullName;

    public void Dispose()
    {
        try
        {
            foreach (var entry in new DirectoryInfo(Path).EnumerateFileSystemInfos("*", SearchOption.AllDirectories))
                entry.Attributes = FileAttributes.Normal;
            Directory.Delete(Path, true);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
