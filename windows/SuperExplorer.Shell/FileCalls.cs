using System.ComponentModel;
using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;

namespace SuperExplorer.Shell;

/// <summary>
/// Renaming one item and copying one file, at any path length, never over another item. Each answers null when done, otherwise
/// the sentence to show. Blocking: call off the UI thread.
/// </summary>
public static class FileCalls
{
    private const int FileNotFound = 2, PathNotFound = 3, AccessDenied = 5, SharingViolation = 32, FileExists = 80, AlreadyExists = 183;

    /// <summary>Gives the item at <paramref name="path"/> a new name in its folder. A change of case alone is a rename like any other.</summary>
    public static unsafe string? Rename(string path, string newName)
    {
        if (FileNaming.Problem(newName) is { } problem) return FileNaming.Message(problem, newName);
        // cut by hand: the old name is taken as the listing gave it, trailing spaces and all
        var cut = path.LastIndexOf('\\');
        var name = path[(cut + 1)..];
        if (string.Equals(name, newName, StringComparison.Ordinal)) return null;
        var target = PathUtil.Combine(path[..cut], newName);
        bool moved;
        fixed (char* from = PathUtil.Extended(path))
        fixed (char* to = PathUtil.Extended(target))
            moved = PInvoke.MoveFileEx(from, to, default); // no MOVEFILE_REPLACE_EXISTING: a taken name is refused
        if (moved) return null;
        var error = Marshal.GetLastPInvokeError();
        return error switch
        {
            FileExists or AlreadyExists => FileNaming.TakenMessage(newName),
            FileNotFound or PathNotFound => $"“{name}” no longer exists.",
            AccessDenied => $"“{name}” can’t be renamed. You don’t have permission, or a program is using it.",
            SharingViolation => $"“{name}” is in use by another program and can’t be renamed right now.",
            _ => $"“{name}” couldn’t be renamed. {new Win32Exception(error).Message}",
        };
    }

    /// <summary>Copies one file (not a folder) to <paramref name="target"/>.</summary>
    public static string? CopyFile(string source, string target)
    {
        var newName = target[(target.LastIndexOf('\\') + 1)..];
        if (FileNaming.Problem(newName) is { } problem) return FileNaming.Message(problem, newName);
        var name = source[(source.LastIndexOf('\\') + 1)..];
        try
        {
            File.Copy(PathUtil.Extended(source), PathUtil.Extended(target), overwrite: false);
            return null;
        }
        catch (FileNotFoundException) { return $"“{name}” no longer exists."; }
        catch (UnauthorizedAccessException) { return $"You don’t have permission to copy “{name}” there."; }
        catch (IOException error)
        {
            return (error.HResult & 0xFFFF) is FileExists or AlreadyExists
                ? FileNaming.TakenMessage(newName)
                : $"“{name}” couldn’t be copied. {error.Message}";
        }
    }
}
