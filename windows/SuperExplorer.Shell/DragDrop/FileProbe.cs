using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Storage.FileSystem;

namespace SuperExplorer.Shell;

/// <summary>
/// The disk, for <see cref="DropRules"/>: who a file is by volume serial number and file id, never by its path. On a drive without
/// lasting ids (FAT, some shares) the resolved path stands in, which is as good as the drive can tell. Blocking: call off the UI
/// thread. No handle outlives a call.
/// </summary>
public sealed class FileProbe : IFileProbe
{
    private const FILE_SHARE_MODE Share =
        FILE_SHARE_MODE.FILE_SHARE_READ | FILE_SHARE_MODE.FILE_SHARE_WRITE | FILE_SHARE_MODE.FILE_SHARE_DELETE;

    public FileFacts? Look(string path, bool followLink)
    {
        if (path.Length == 0) return null;
        var attributes = Attributes(path);
        if (attributes == uint.MaxValue) return null;
        var isLink = ((FileAttributes)attributes).HasFlag(FileAttributes.ReparsePoint);
        var directory = ((FileAttributes)attributes).HasFlag(FileAttributes.Directory);
        var handle = Open(path, followLink);
        if (handle.IsNull) return null;
        try
        {
            var volume = Volume(handle);
            var key = Id(handle);
            if (followLink && isLink && Final(handle) is { } real) directory = Directory.Exists(PathUtil.Extended(real));
            return new FileFacts(new FileIdentity(volume, key ?? "path:" + PathUtil.Normalize(RealPath(path)).ToLowerInvariant()),
                directory, isLink && !followLink);
        }
        finally { PInvoke.CloseHandle(handle); }
    }

    public string RealPath(string path) => RealPaths.Of(path);

    private static unsafe uint Attributes(string path)
    {
        fixed (char* p = PathUtil.ForApi(path)) return PInvoke.GetFileAttributes(p);
    }

    private static unsafe HANDLE Open(string path, bool followLink)
    {
        HANDLE handle;
        var flags = FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_BACKUP_SEMANTICS;
        if (!followLink) flags |= FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_OPEN_REPARSE_POINT;
        fixed (char* p = PathUtil.ForApi(path))
            handle = PInvoke.CreateFile(p, 0, Share, null, FILE_CREATION_DISPOSITION.OPEN_EXISTING, flags, HANDLE.Null);
        return (nint)handle.Value == -1 ? HANDLE.Null : handle;
    }

    private static unsafe uint Volume(HANDLE handle)
    {
        uint serial = 0, length = 0, flags = 0;
        var system = stackalloc char[32];
        return PInvoke.GetVolumeInformationByHandle(handle, default, 0, &serial, &length, &flags, system, 32) ? serial : 0;
    }

    /// <summary>The file id in hex, only where the drive keeps lasting ones.</summary>
    private static unsafe string? Id(HANDLE handle)
    {
        uint serial = 0, length = 0, flags = 0;
        var system = stackalloc char[32];
        if (!PInvoke.GetVolumeInformationByHandle(handle, default, 0, &serial, &length, &flags, system, 32)) return null;
        if (new string(system) is not ("NTFS" or "ReFS")) return null;
        FILE_ID_INFO info;
        if (!PInvoke.GetFileInformationByHandleEx(handle, FILE_INFO_BY_HANDLE_CLASS.FileIdInfo, &info, (uint)sizeof(FILE_ID_INFO)))
            return null;
        return Convert.ToHexString(new ReadOnlySpan<byte>(&info.FileId, sizeof(FILE_ID_128)));
    }

    private static unsafe string? Final(HANDLE handle)
    {
        var buffer = new char[32768];
        uint length;
        fixed (char* b = buffer) length = PInvoke.GetFinalPathNameByHandle(handle, b, (uint)buffer.Length, default);
        return length == 0 || length >= buffer.Length ? null : PathUtil.Normalize(new string(buffer, 0, (int)length));
    }
}
