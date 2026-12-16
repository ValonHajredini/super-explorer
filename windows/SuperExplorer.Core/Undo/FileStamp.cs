using System.Security.Cryptography;
using System.Text;

namespace SuperExplorer.Core;

/// <summary>
/// A fingerprint of what is at a path: the names, sizes and modification times of everything under a created item. Undoing a copy
/// (or a duplicate, or a new item) removes it only while its stamp is still the one it had when it was made — a duplicated folder
/// the user has worked in is left alone. Folder times are ignored (a program that only looks at a folder can move them);
/// <c>desktop.ini</c> and <c>Thumbs.db</c> are ignored (Windows adds them on its own). Times count in whole 2-second steps, the
/// finest every drive keeps. Blocking: call off the UI thread.
/// </summary>
public static class FileStamp
{
    public static string? Of(string path)
    {
        try
        {
            var lines = new List<string>();
            var api = PathUtil.ForApi(path);
            if (File.Exists(api))
            {
                var info = new FileInfo(api);
                lines.Add($"f|{info.Length}|{Seconds(info.LastWriteTimeUtc)}");
            }
            else if (Directory.Exists(api))
            {
                lines.Add("d");
                Walk(api, "", lines);
            }
            else return null;
            lines.Sort(StringComparer.Ordinal);
            return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(string.Join('\n', lines))));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
    }

    private static long Seconds(DateTime utc) => utc.Ticks / (2 * TimeSpan.TicksPerSecond);

    private static bool Ignored(string name) =>
        name.Equals("desktop.ini", StringComparison.OrdinalIgnoreCase) || name.Equals("Thumbs.db", StringComparison.OrdinalIgnoreCase);

    private static void Walk(string folder, string prefix, List<string> lines)
    {
        foreach (var entry in new DirectoryInfo(folder).EnumerateFileSystemInfos())
        {
            if (Ignored(entry.Name)) continue;
            var name = prefix + entry.Name.ToLowerInvariant();
            if (entry is FileInfo file) lines.Add($"f|{name}|{file.Length}|{Seconds(file.LastWriteTimeUtc)}");
            else
            {
                lines.Add($"d|{name}");
                // a link or junction is itself, never walked into
                if (!entry.Attributes.HasFlag(FileAttributes.ReparsePoint)) Walk(entry.FullName, name + "\\", lines);
            }
        }
    }
}
