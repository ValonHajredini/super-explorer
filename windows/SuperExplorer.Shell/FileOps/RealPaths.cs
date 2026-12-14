using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Storage.FileSystem;

namespace SuperExplorer.Shell;

/// <summary>A path with every junction and symbolic link resolved, as the disk itself spells it.</summary>
public static class RealPaths
{
    /// <summary>The path itself when the disk cannot say.</summary>
    public static unsafe string Of(string path)
    {
        path = PathUtil.Normalize(path);
        fixed (char* p = PathUtil.ForApi(path))
        {
            var handle = PInvoke.CreateFile(p, 0,
                FILE_SHARE_MODE.FILE_SHARE_READ | FILE_SHARE_MODE.FILE_SHARE_WRITE | FILE_SHARE_MODE.FILE_SHARE_DELETE, null,
                FILE_CREATION_DISPOSITION.OPEN_EXISTING, FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_BACKUP_SEMANTICS, default);
            if ((nint)handle.Value == -1) return path;
            try
            {
                var buffer = new char[32768];
                fixed (char* b = buffer)
                {
                    var length = PInvoke.GetFinalPathNameByHandle(handle, b, (uint)buffer.Length, default);
                    return length == 0 || length >= buffer.Length ? path : PathUtil.Normalize(new string(b, 0, (int)length));
                }
            }
            finally { PInvoke.CloseHandle(handle); }
        }
    }
}
