using System.Diagnostics;
using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Storage.FileSystem;

namespace SuperExplorer.Shell;

/// <summary>
/// The app's ONE folder walker (w_27; the Mac's <c>FolderSize.measure</c>): a folder and everything below it with
/// <c>FindFirstFileEx</c> (basic info, large fetch) — names, attributes and sizes arrive with the listing. Nothing is followed: a
/// junction, a symbolic link or a mount point is one item and weighs nothing, so nothing outside the folder's own tree is counted and
/// no loop can run. Logical bytes are the files' data; allocated bytes are what the disk holds (compressed and sparse files weigh what
/// they occupy), and a file with several hard links counts once (by its volume and file id). Blocking: call it off the UI thread;
/// <c>cancel</c> is asked at every entry.
/// </summary>
public static class FolderWalker
{
    private const int ErrorNoMoreFiles = 18;
    private const FILE_SHARE_MODE Share = FILE_SHARE_MODE.FILE_SHARE_READ | FILE_SHARE_MODE.FILE_SHARE_WRITE | FILE_SHARE_MODE.FILE_SHARE_DELETE;

    /// <summary>
    /// Null when <paramref name="cancel"/> said so. A folder that cannot be opened at all answers a total with one unreadable folder.
    /// <paramref name="progress"/> hears the running totals about every <paramref name="progressInterval"/> (never after the walk is over).
    /// </summary>
    public static unsafe FolderTotals? Measure(
        string folder, Func<bool>? cancel = null, Action<FolderTotals>? progress = null, double progressInterval = 0.15)
    {
        long logical = 0, allocated = 0;
        var items = 0;
        var unreadable = 0;
        var clock = Stopwatch.StartNew();
        var lastProgress = 0.0;
        var linked = new HashSet<(uint, Guid)>();
        var pending = new Stack<string>();
        pending.Push(PathUtil.Normalize(folder));
        var first = true;
        while (pending.Count > 0)
        {
            var current = pending.Pop();
            var pattern = PathUtil.ForApi(current.EndsWith('\\') ? current + "*" : current + "\\*");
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
                if (error != 2 || (first && !Directory.Exists(PathUtil.ForApi(current)))) unreadable++; // (2: gone while we walked)
                first = false;
                continue;
            }
            first = false;
            try
            {
                do
                {
                    if (cancel?.Invoke() == true) return null;
                    var name = data.cFileName.ToString();
                    if (name is "." or "..") continue;
                    var attributes = (FileAttributes)data.dwFileAttributes;
                    items++;
                    var isDirectory = attributes.HasFlag(FileAttributes.Directory);
                    // a link of any kind weighs nothing and is not followed; a cloud placeholder is a real file or folder whose data is elsewhere
                    var isLink = attributes.HasFlag(FileAttributes.ReparsePoint) && !IsCloud(data.dwReserved0);
                    if (isDirectory)
                    {
                        if (!isLink) pending.Push((current.EndsWith('\\') ? current : current + "\\") + name);
                        continue;
                    }
                    var size = ((long)data.nFileSizeHigh << 32) | data.nFileSizeLow;
                    if (size == 0 && !attributes.HasFlag(FileAttributes.SparseFile)) continue;
                    var path = (current.EndsWith('\\') ? current : current + "\\") + name;
                    var (bytesOnDisk, id) = isLink ? (0L, null) : Allocation(path, size);
                    if (id is { } known && !linked.Add(known)) continue; // another name of a file already counted
                    logical += isLink ? 0 : size;
                    allocated += bytesOnDisk;
                    if (progress != null && clock.Elapsed.TotalSeconds - lastProgress >= progressInterval)
                    {
                        lastProgress = clock.Elapsed.TotalSeconds;
                        progress(new FolderTotals(items, logical, allocated, unreadable));
                    }
                } while (PInvoke.FindNextFile(find, &data));
            }
            finally
            {
                PInvoke.FindClose(find);
            }
        }
        return new FolderTotals(items, logical, allocated, unreadable);
    }

    /// <summary>OneDrive and the other cloud-file providers: <c>IO_REPARSE_TAG_CLOUD_*</c> (0x9000001A, 0x9000101A… 0x9000F01A).</summary>
    private static bool IsCloud(uint tag) => (tag & 0xFFFF0FFF) == 0x9000001A;

    /// <summary>What the disk holds for the file, and — for a file with more than one name — which file it is.</summary>
    private static unsafe (long Allocated, (uint, Guid)? Id) Allocation(string path, long size)
    {
        HANDLE handle;
        fixed (char* p = PathUtil.ForApi(path))
            handle = PInvoke.CreateFile(p, 0x80 /* FILE_READ_ATTRIBUTES */, Share, null, FILE_CREATION_DISPOSITION.OPEN_EXISTING,
                FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_OPEN_REPARSE_POINT, HANDLE.Null);
        // a file we may not look at is counted by its size
        if ((nint)handle.Value == -1 || handle.IsNull) return (size, null);
        try
        {
            FILE_STANDARD_INFO info;
            if (!PInvoke.GetFileInformationByHandleEx(handle, FILE_INFO_BY_HANDLE_CLASS.FileStandardInfo, &info, (uint)sizeof(FILE_STANDARD_INFO)))
                return (size, null);
            if (info.NumberOfLinks <= 1) return (info.AllocationSize, null);
            FILE_ID_INFO id;
            if (!PInvoke.GetFileInformationByHandleEx(handle, FILE_INFO_BY_HANDLE_CLASS.FileIdInfo, &id, (uint)sizeof(FILE_ID_INFO)))
                return (info.AllocationSize, null);
            var bytes = new ReadOnlySpan<byte>(&id.FileId, 16);
            return (info.AllocationSize, ((uint)id.VolumeSerialNumber, new Guid(bytes)));
        }
        finally { PInvoke.CloseHandle(handle); }
    }
}
