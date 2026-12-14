using System.ComponentModel;
using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Storage.FileSystem;

namespace SuperExplorer.Shell;

/// <summary>
/// Lists one folder with <c>FindFirstFileEx</c> — basic info (no 8.3 names) and the large-fetch flag, the cheapest full listing Windows
/// has: name, attributes, size and dates arrive with the name, nothing is opened per file. Always off the caller's thread.
/// Hidden and system items are listed with their flags set, never dropped: showing them or not is the pane's decision.
/// An entry's path is always <c>&lt;the folder as it was asked for&gt;\&lt;name&gt;</c>.
/// </summary>
public sealed class DirectoryLister : IDirectoryLister
{
    private const int ErrorFileNotFound = 2, ErrorNoMoreFiles = 18;

    public Task<DirectoryListing> ListAsync(string folder, CancellationToken cancel = default) =>
        Task.Run(() => List(folder, cancel), cancel);

    /// <summary>The blocking listing. Never throws for a folder that cannot be read: the answer carries the Win32 error.</summary>
    public static unsafe DirectoryListing List(string folder, CancellationToken cancel = default)
    {
        var normalized = PathUtil.Normalize(folder);
        var entries = new List<FileEntry>();
        // the folder's own name decides whether the prefix is needed, not the "*" after it
        var pattern = PathUtil.Combine(normalized, "*");
        if (pattern.Length >= 248 || PathUtil.ForApi(normalized) != normalized) pattern = PathUtil.Extended(pattern);
        WIN32_FIND_DATAW data;
        HANDLE find;
        fixed (char* p = pattern)
            find = PInvoke.FindFirstFileEx(
                p, FINDEX_INFO_LEVELS.FindExInfoBasic, &data, FINDEX_SEARCH_OPS.FindExSearchNameMatch, null,
                FIND_FIRST_EX_FLAGS.FIND_FIRST_EX_LARGE_FETCH);
        if ((nint)find.Value == -1)
        {
            var error = Marshal.GetLastPInvokeError();
            // the root of an empty drive has not even "." and "..": "file not found" there means "no files"
            if (error == ErrorFileNotFound && IsDirectory(normalized)) return new DirectoryListing(normalized, entries);
            return Failure(normalized, error);
        }
        try
        {
            do
            {
                cancel.ThrowIfCancellationRequested();
                var name = data.cFileName.ToString();
                if (name is "." or "..") continue;
                var attributes = (FileAttributes)data.dwFileAttributes;
                var isDirectory = attributes.HasFlag(FileAttributes.Directory);
                entries.Add(new FileEntry
                {
                    Path = PathUtil.Combine(normalized, name),
                    Name = name,
                    IsDirectory = isDirectory,
                    IsHidden = attributes.HasFlag(FileAttributes.Hidden),
                    IsSystem = attributes.HasFlag(FileAttributes.System),
                    // dwReserved0 is the reparse tag when the item is a reparse point
                    Link = LinkKinds.Of(name, isDirectory, attributes, data.dwReserved0),
                    Size = isDirectory ? null : ((long)data.nFileSizeHigh << 32) | data.nFileSizeLow,
                    Modified = Time(data.ftLastWriteTime),
                    Created = Time(data.ftCreationTime),
                    Kind = ShellTypeNames.For(name, isDirectory),
                });
            } while (PInvoke.FindNextFile(find, &data));
            var end = Marshal.GetLastPInvokeError();
            if (end != ErrorNoMoreFiles && end != 0) return Failure(normalized, end);
        }
        finally
        {
            PInvoke.FindClose(find);
        }
        return new DirectoryListing(normalized, entries);
    }

    private static DirectoryListing Failure(string folder, int error) =>
        new(folder, [], error, new Win32Exception(error).Message);

    private static DateTime? Time(System.Runtime.InteropServices.ComTypes.FILETIME time)
    {
        var ticks = ((long)time.dwHighDateTime << 32) | (uint)time.dwLowDateTime;
        if (ticks <= 0) return null;
        try { return DateTime.FromFileTimeUtc(ticks); }
        catch (ArgumentOutOfRangeException) { return null; }
    }

    private static unsafe bool IsDirectory(string path)
    {
        uint attributes;
        // a share is asked about with its closing backslash
        var asked = PathUtil.IsRoot(path) && !path.EndsWith('\\') ? path + "\\" : path;
        fixed (char* p = PathUtil.ForApi(asked)) attributes = PInvoke.GetFileAttributes(p);
        return attributes != PInvoke.INVALID_FILE_ATTRIBUTES && ((FileAttributes)attributes).HasFlag(FileAttributes.Directory);
    }
}
