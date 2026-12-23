using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Storage.FileSystem;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>What a file was when the list was made (§13.6): the sender compares it before it sends the file again. Size, last write (FILETIME ticks) and the file's identity (volume + file id).</summary>
public sealed record SuperDropFileStamp(long Size, long WriteTime, uint Volume, Guid FileId)
{
    private const FileShare All = FileShare.ReadWrite | FileShare.Delete;

    /// <summary>The stamp of the file now, or null when it cannot be read (gone, locked, not a file).</summary>
    public static unsafe SuperDropFileStamp? Read(string path)
    {
        HANDLE handle;
        fixed (char* p = PathUtil.Extended(path))
            handle = PInvoke.CreateFile(p, 0x80 /* FILE_READ_ATTRIBUTES */, FILE_SHARE_MODE.FILE_SHARE_READ | FILE_SHARE_MODE.FILE_SHARE_WRITE | FILE_SHARE_MODE.FILE_SHARE_DELETE, null,
                FILE_CREATION_DISPOSITION.OPEN_EXISTING, FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_OPEN_REPARSE_POINT, HANDLE.Null);
        if ((nint)handle.Value == -1 || handle.IsNull) return null;
        try
        {
            FILE_ID_INFO id;
            BY_HANDLE_FILE_INFORMATION info;
            if (!PInvoke.GetFileInformationByHandleEx(handle, FILE_INFO_BY_HANDLE_CLASS.FileIdInfo, &id, (uint)sizeof(FILE_ID_INFO))) return null;
            if (!PInvoke.GetFileInformationByHandle(handle, &info)) return null;
            if ((info.dwFileAttributes & (uint)FileAttributes.Directory) != 0) return null;
            var write = ((long)info.ftLastWriteTime.dwHighDateTime << 32) | info.ftLastWriteTime.dwLowDateTime;
            var size = ((long)info.nFileSizeHigh << 32) | info.nFileSizeLow;
            return new SuperDropFileStamp(size, write, (uint)id.VolumeSerialNumber, new Guid(new ReadOnlySpan<byte>(&id.FileId, 16)));
        }
        finally { PInvoke.CloseHandle(handle); }
    }

    /// <summary>Opens a file for sending: shared with everybody (a program that has it open is no reason to stop), read front to back.</summary>
    public static FileStream OpenForSending(string path) =>
        new(PathUtil.Extended(path), FileMode.Open, FileAccess.Read, All, 1 << 16, FileOptions.SequentialScan | FileOptions.Asynchronous);
}

/// <summary>What the volume a folder is on says about itself (§10.3): room, the most one file can hold, whether it has named streams.</summary>
public sealed record SuperDropVolumeFacts(long? FreeBytes, long? MaxFileSize, string? FileSystem, bool? SupportsNamedStreams);

public static class SuperDropVolume
{
    /// <summary>
    /// Asks the volume. Free space is what is available to this user (quotas count). The largest file is the file system's own limit from its name as the volume
    /// reports it (Windows has no call for it): FAT and FAT32 4 GiB − 1, NTFS 16 TiB − 64 KiB, exFAT and ReFS no practical limit; a file system it does not know gives null
    /// (no refusal). Never guessed from a drive letter. Every answer may be null ("cannot be told": the caller does not refuse).
    /// </summary>
    public static unsafe SuperDropVolumeFacts Read(string folder)
    {
        long? free = null;
        string? fileSystem = null;
        bool? streams = null;
        try
        {
            var full = Path.GetFullPath(folder);
            ulong available = 0;
            fixed (char* p = PathUtil.Extended(full))
                if (PInvoke.GetDiskFreeSpaceEx(p, &available, null, null)) free = (long)Math.Min(available, long.MaxValue);
            var root = Path.GetPathRoot(full);
            if (!string.IsNullOrEmpty(root))
            {
                var name = new char[64];
                uint flags;
                fixed (char* r = root.EndsWith('\\') ? root : root + "\\")
                fixed (char* n = name)
                {
                    if (PInvoke.GetVolumeInformation(r, null, 0, null, null, &flags, n, (uint)name.Length))
                    {
                        fileSystem = new string(n);
                        streams = (flags & 0x00040000 /* FILE_NAMED_STREAMS */) != 0;
                    }
                }
            }
        }
        catch (Exception e) when (e is ArgumentException or IOException or NotSupportedException or DllNotFoundException) { }
        return new SuperDropVolumeFacts(free, MaxFileSizeOf(fileSystem), fileSystem, streams);
    }

    public static long? MaxFileSizeOf(string? fileSystem) => fileSystem?.ToUpperInvariant() switch
    {
        "FAT" or "FAT32" => (1L << 32) - 1,
        "NTFS" => (1L << 44) - 64 * 1024,
        "EXFAT" or "REFS" or "UDF" => long.MaxValue,
        _ => null,
    };
}

/// <summary>Reading a file's alternate stream <c>superdrop.mac</c> (and writing it): cheap when there is none (one failed open, no exception).</summary>
internal static unsafe class SuperDropStreams
{
    public const string Mac = "superdrop.mac";
    public const string Zone = "Zone.Identifier";

    public static byte[]? Read(string path, string stream, long limit)
    {
        HANDLE handle;
        fixed (char* p = PathUtil.Extended(path) + ":" + stream)
            handle = PInvoke.CreateFile(p, 0x80000000 /* GENERIC_READ */, FILE_SHARE_MODE.FILE_SHARE_READ | FILE_SHARE_MODE.FILE_SHARE_WRITE | FILE_SHARE_MODE.FILE_SHARE_DELETE, null,
                FILE_CREATION_DISPOSITION.OPEN_EXISTING, FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_OPEN_REPARSE_POINT, HANDLE.Null);
        if ((nint)handle.Value == -1 || handle.IsNull) return null;
        using var file = new FileStream(new Microsoft.Win32.SafeHandles.SafeFileHandle((nint)handle.Value, true), FileAccess.Read, 1, false);
        if (file.Length > limit) return null;
        var bytes = new byte[file.Length];
        file.ReadExactly(bytes);
        return bytes;
    }

    /// <summary>Writes (creates or replaces) the stream. False when the volume has no named streams or refuses.</summary>
    public static bool Write(string path, string stream, ReadOnlySpan<byte> content)
    {
        try
        {
            using var file = new FileStream(PathUtil.Extended(path) + ":" + stream, FileMode.Create, FileAccess.Write, FileShare.None, 1);
            file.Write(content);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or NotSupportedException or ArgumentException) { return false; }
    }
}
