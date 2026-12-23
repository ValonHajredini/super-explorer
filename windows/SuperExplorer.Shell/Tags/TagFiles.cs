using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
using SuperExplorer.Core;

namespace SuperExplorer.Shell;

/// <summary>
/// A file's tags in the NTFS alternate data stream <c>:SuperExplorer.Tags</c> on the file (or folder) itself (w_40). The stream travels
/// with a move on its drive and with a copy to another NTFS drive, and is lost by FAT / exFAT, most uploads and ZIPs (a drive that cannot
/// hold it is said so, never skipped quietly). Writing it changes neither the file's content nor its modified date. Blocking: call off the
/// UI thread. No handle outlives a call.
/// </summary>
public sealed class TagFiles : ITagFiles
{
    private const uint GenericRead = 0x80000000, GenericWrite = 0x40000000;
    private const uint ShareAll = 7; // read, write, delete: a file another program has open is still tagged
    private const uint OpenExisting = 3, CreateAlways = 2;
    private const uint BackupSemantics = 0x02000000; // a folder can be opened too
    private const uint NamedStreams = 0x00040000; // FILE_NAMED_STREAMS: the volume keeps alternate data streams
    private const int ErrorFileNotFound = 2, ErrorPathNotFound = 3, ErrorAccessDenied = 5, ErrorSharingViolation = 32, ErrorInvalidName = 123;
    private const int Limit = 1 << 20; // a stream larger than this is not ours

    /// <summary>
    /// A seam for tests: asked first whether the drive of a path keeps streams (null = ask the volume). It stands in for an exFAT or FAT
    /// drive where one cannot be mounted without administrator rights.
    /// </summary>
    public Func<string, bool?>? SupportOverride { get; init; }

    public TagRead Read(string path)
    {
        if (!Exists(path)) return new TagRead(TagReadStatus.Missing, []);
        if (!KeepsTags(path)) return new TagRead(TagReadStatus.UnsupportedDrive, []);
        using var handle = Open(path, GenericRead, OpenExisting);
        if (handle.IsInvalid)
        {
            return Marshal.GetLastWin32Error() switch
            {
                ErrorFileNotFound => TagRead.None, // no stream: no tags
                ErrorPathNotFound => new TagRead(TagReadStatus.Missing, []),
                ErrorAccessDenied or ErrorSharingViolation => new TagRead(TagReadStatus.Denied, []),
                ErrorInvalidName => new TagRead(TagReadStatus.UnsupportedDrive, []),
                _ => new TagRead(TagReadStatus.Denied, []),
            };
        }
        try
        {
            using var stream = new FileStream(handle, FileAccess.Read, 1);
            if (stream.Length > Limit) return new TagRead(TagReadStatus.Unreadable, []);
            var bytes = new byte[stream.Length];
            stream.ReadExactly(bytes);
            return TagCodec.Decode(bytes) is { } tags ? new TagRead(TagReadStatus.Ok, tags) : new TagRead(TagReadStatus.Unreadable, []);
        }
        catch (IOException) { return new TagRead(TagReadStatus.Denied, []); }
    }

    public TagWriteStatus Write(string path, IReadOnlyList<FileTag> tags)
    {
        if (!Exists(path)) return TagWriteStatus.Missing;
        if (!KeepsTags(path)) return TagWriteStatus.UnsupportedDrive;
        // NTFS dates the whole file when one of its streams is written or removed: put the file's own date back once the handle is closed
        var modified = ModifiedOf(path);
        var status = WriteStream(path, tags);
        if (modified is { } date) RestoreModified(path, date);
        return status;
    }

    private static TagWriteStatus WriteStream(string path, IReadOnlyList<FileTag> tags)
    {
        if (tags.Count == 0)
        {
            if (DeleteFileW(Stream(path)) || Marshal.GetLastWin32Error() == ErrorFileNotFound) return TagWriteStatus.Done;
            return Denied(path);
        }
        using var handle = Open(path, GenericWrite, CreateAlways);
        if (handle.IsInvalid) return Marshal.GetLastWin32Error() is ErrorInvalidName ? TagWriteStatus.UnsupportedDrive : Denied(path);
        try
        {
            using var stream = new FileStream(handle, FileAccess.Write, 1);
            stream.Write(TagCodec.Encode(tags));
            return TagWriteStatus.Done;
        }
        catch (IOException) { return Denied(path); }
    }

    private static DateTime? ModifiedOf(string path)
    {
        try { return File.GetLastWriteTimeUtc(Prepared(path)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    private static void RestoreModified(string path, DateTime date)
    {
        var target = Prepared(path);
        try
        {
            if (File.GetLastWriteTimeUtc(target) == date) return;
            if (Directory.Exists(target)) Directory.SetLastWriteTimeUtc(target, date); else File.SetLastWriteTimeUtc(target, date);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } // the tags are written; only the date could not be kept
    }

    public TagVolume VolumeOf(string path)
    {
        var root = RootOf(path);
        var target = Exists(path) ? path : root;
        using var handle = CreateFileW(Prepared(target), 0, ShareAll, 0, OpenExisting, BackupSemantics, 0);
        var label = new StringBuilder(261);
        var system = new StringBuilder(64);
        string? fileSystem = null;
        string? name = null;
        var flags = 0u;
        if (!handle.IsInvalid && GetVolumeInformationByHandleW(handle, label, label.Capacity, out _, out _, out flags, system, system.Capacity))
        {
            fileSystem = system.ToString();
            name = label.ToString();
        }
        var keeps = SupportOverride?.Invoke(path) ?? ((flags & NamedStreams) != 0 && TagSupport.ForFileSystem(fileSystem) != false);
        return new TagVolume(root, name, fileSystem, keeps);
    }

    private bool KeepsTags(string path) => SupportOverride?.Invoke(path) ?? VolumeOf(path).KeepsTags;

    private static TagWriteStatus Denied(string path)
    {
        try
        {
            var attributes = File.GetAttributes(Prepared(path));
            if ((attributes & FileAttributes.ReadOnly) != 0 && (attributes & FileAttributes.Directory) == 0) return TagWriteStatus.ReadOnly;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return TagWriteStatus.Denied;
    }

    private static bool Exists(string path)
    {
        try { return File.Exists(Prepared(path)) || Directory.Exists(Prepared(path)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException) { return false; }
    }

    private static string RootOf(string path) => PathUtil.RootOf(path) is { Length: > 0 } root ? root : @"C:\";

    private static string Stream(string path) => Prepared(path) + ":" + TagCodec.StreamName;

    private static string Prepared(string path) => PathUtil.ForApi(PathUtil.Normalize(path));

    private static SafeFileHandle Open(string path, uint access, uint disposition) =>
        CreateFileW(Stream(path), access, ShareAll, 0, disposition, BackupSemantics, 0);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern SafeFileHandle CreateFileW(string name, uint access, uint share, nint security, uint disposition, uint flags, nint template);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DeleteFileW(string name);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetVolumeInformationByHandleW(SafeFileHandle file, StringBuilder label, int labelSize, out uint serial, out uint maxComponent,
        out uint flags, StringBuilder system, int systemSize);
}
