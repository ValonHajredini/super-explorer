using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Storage.FileSystem;

namespace SuperExplorer.Shell;

/// <summary>
/// What still names a folder after it was renamed or moved on its drive: the volume's serial number and the NTFS (or ReFS) file
/// id. Other file systems and shares have no lasting ids. Blocking: call off the UI thread. No handle outlives a call.
/// </summary>
public static class FolderIdentity
{
    /// <summary>"serial:id" in hex; null when there is no folder there or its drive has no lasting ids.</summary>
    public static unsafe string? Of(string path)
    {
        if (path.StartsWith(@"\\", StringComparison.Ordinal)) return null;
        var handle = Open(path);
        if (handle.IsNull) return null;
        try
        {
            if (Serial(handle) is null) return null;
            FILE_ID_INFO info;
            if (!PInvoke.GetFileInformationByHandleEx(handle, FILE_INFO_BY_HANDLE_CLASS.FileIdInfo, &info, (uint)sizeof(FILE_ID_INFO)))
                return null;
            var id = new ReadOnlySpan<byte>(&info.FileId, sizeof(FILE_ID_128));
            return $"{info.VolumeSerialNumber:x}:{Convert.ToHexString(id)}";
        }
        finally { PInvoke.CloseHandle(handle); }
    }

    /// <summary>
    /// Where the folder with this id is now, on the drive of <paramref name="oldPath"/>; null when it is nowhere there (deleted),
    /// or the drive is another one.
    /// </summary>
    public static unsafe string? PathOf(string id, string oldPath)
    {
        var parts = id.Split(':');
        var root = PathUtil.RootOf(oldPath);
        if (parts.Length != 2 || parts[1].Length != 32 || root.Length == 0 || root.StartsWith(@"\\", StringComparison.Ordinal)) return null;
        var hint = Open(root);
        if (hint.IsNull) return null;
        try
        {
            if (Serial(hint) is null) return null;
            FILE_ID_INFO own;
            if (!PInvoke.GetFileInformationByHandleEx(hint, FILE_INFO_BY_HANDLE_CLASS.FileIdInfo, &own, (uint)sizeof(FILE_ID_INFO))
                || $"{own.VolumeSerialNumber:x}" != parts[0])
                return null;
            var descriptor = new FILE_ID_DESCRIPTOR { dwSize = (uint)sizeof(FILE_ID_DESCRIPTOR), Type = FILE_ID_TYPE.ExtendedFileIdType };
            var bytes = Convert.FromHexString(parts[1]);
            fixed (byte* p = bytes) descriptor.Anonymous.ExtendedFileId = *(FILE_ID_128*)p;
            var found = PInvoke.OpenFileById(hint, &descriptor, 0, Share, null, FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_BACKUP_SEMANTICS);
            if (found.IsNull || (nint)found.Value == -1) return null;
            try
            {
                var buffer = new char[32768];
                uint length;
                fixed (char* p = buffer)
                    length = PInvoke.GetFinalPathNameByHandle(found, p, (uint)buffer.Length, GETFINALPATHNAMEBYHANDLE_FLAGS.VOLUME_NAME_DOS);
                if (length == 0 || length >= buffer.Length) return null;
                var path = PathUtil.Normalize(new string(buffer, 0, (int)length));
                // the drive may be known by another letter than the one the handle names (subst): keep ours
                return PathUtil.Normalize(root + path[PathUtil.RootOf(path).Length..]);
            }
            finally { PInvoke.CloseHandle(found); }
        }
        catch (FormatException) { return null; }
        finally { PInvoke.CloseHandle(hint); }
    }

    private const FILE_SHARE_MODE Share =
        FILE_SHARE_MODE.FILE_SHARE_READ | FILE_SHARE_MODE.FILE_SHARE_WRITE | FILE_SHARE_MODE.FILE_SHARE_DELETE;

    private static unsafe HANDLE Open(string path)
    {
        HANDLE handle;
        fixed (char* p = PathUtil.ForApi(path))
            handle = PInvoke.CreateFile(p, 0, Share, null, FILE_CREATION_DISPOSITION.OPEN_EXISTING,
                FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_BACKUP_SEMANTICS, HANDLE.Null);
        return (nint)handle.Value == -1 ? HANDLE.Null : handle;
    }

    /// <summary>The volume's serial number, only where file ids last.</summary>
    private static unsafe uint? Serial(HANDLE handle)
    {
        uint serial = 0, length = 0, flags = 0;
        var system = stackalloc char[32];
        if (!PInvoke.GetVolumeInformationByHandle(handle, default, 0, &serial, &length, &flags, system, 32)) return null;
        var name = new string(system);
        return name is "NTFS" or "ReFS" ? serial : null;
    }
}
