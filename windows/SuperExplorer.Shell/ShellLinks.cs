using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Storage.FileSystem;
using Windows.Win32.System.Com;
using Windows.Win32.UI.Shell;

namespace SuperExplorer.Shell;

/// <summary>
/// Where shortcuts (<c>.lnk</c>), symbolic links and junctions lead. Blocking (a target on a dead share takes long): call off the
/// UI thread. Never shows a window, searches for a moved original or mounts anything.
/// </summary>
public static class ShellLinks
{
    private const int AccessDenied = 5;
    private const uint NoAttributes = uint.MaxValue;

    public static LinkTarget Resolve(FileEntry entry)
    {
        var path = entry.Path;
        var kind = entry.Link;
        // a chain (a shortcut to a link to a shortcut) is followed; a loop ends as broken
        for (var step = 0; step < 16; step++)
        {
            string target;
            if (kind == LinkKind.Shortcut)
            {
                // unreadable, or a target that is no file: Windows knows what to do with the shortcut
                if (ReadShortcut(path) is not { Length: > 0 } stored) return new LinkTarget(LinkTargetKind.Shell);
                target = PathUtil.Normalize(stored);
            }
            else if (kind is LinkKind.SymbolicLink or LinkKind.Junction)
            {
                if (FinalPath(path, out var why) is not { } final) return Lost(why);
                target = final;
            }
            else return new LinkTarget(LinkTargetKind.Shell);

            var attributes = Attributes(target, out var error);
            if (attributes == NoAttributes) return Lost(error);
            var found = (FileAttributes)attributes;
            // what the target points on to may itself be gone
            if (found.HasFlag(FileAttributes.ReparsePoint) && FinalPath(target, out var lost) == null) return Lost(lost);
            if (found.HasFlag(FileAttributes.Directory)) return new LinkTarget(LinkTargetKind.Folder, target);
            kind = LinkKinds.Of(PathUtil.Name(target), false, found, 0);
            if (kind == LinkKind.None) return new LinkTarget(LinkTargetKind.Shell);
            path = target;
        }
        return new LinkTarget(LinkTargetKind.Broken);
    }

    /// <summary>A target we may not look at is not a broken one: Windows gets to say what is wrong with it.</summary>
    private static LinkTarget Lost(int error) => new(error == AccessDenied ? LinkTargetKind.Shell : LinkTargetKind.Broken);

    private static unsafe uint Attributes(string path, out int error)
    {
        uint attributes;
        fixed (char* p = PathUtil.ForApi(path)) attributes = PInvoke.GetFileAttributes(p);
        error = attributes == NoAttributes ? Marshal.GetLastPInvokeError() : 0;
        return attributes;
    }

    /// <summary>The path at the end of every link in <paramref name="path"/>; null when there is nothing there.</summary>
    private static unsafe string? FinalPath(string path, out int error)
    {
        error = 0;
        HANDLE handle;
        fixed (char* p = PathUtil.ForApi(path))
            handle = PInvoke.CreateFile(p, 0,
                FILE_SHARE_MODE.FILE_SHARE_READ | FILE_SHARE_MODE.FILE_SHARE_WRITE | FILE_SHARE_MODE.FILE_SHARE_DELETE, null,
                FILE_CREATION_DISPOSITION.OPEN_EXISTING, FILE_FLAGS_AND_ATTRIBUTES.FILE_FLAG_BACKUP_SEMANTICS, HANDLE.Null);
        if ((nint)handle.Value == -1)
        {
            error = Marshal.GetLastPInvokeError();
            return null;
        }
        try
        {
            var buffer = new char[32768];
            uint length;
            fixed (char* to = buffer) length = PInvoke.GetFinalPathNameByHandle(handle, to, (uint)buffer.Length, default);
            // a volume mounted on a folder and nowhere else has no drive letter: the link's own path stands for it
            if (length == 0 || length >= buffer.Length) return path;
            var final = PathUtil.Normalize(new string(buffer, 0, (int)length));
            return PathUtil.RootOf(final).Length == 0 ? path : final;
        }
        finally
        {
            PInvoke.CloseHandle(handle);
        }
    }

    /// <summary>The path a shortcut stores: "" when it points at no file, null when it cannot be read. On a thread of its own
    /// (a single-threaded apartment, which the shell wants).</summary>
    internal static string? ReadShortcut(string shortcut)
    {
        string? result = null;
        var thread = new Thread(() => result = Load(shortcut)) { IsBackground = true, Name = "SuperExplorer shortcut" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        return result;
    }

    private static unsafe string? Load(string shortcut)
    {
        // IPersistFile takes no long path: the short names then, if the volume has them
        if (FileOpener.ForShell(shortcut) is not { } usable) return null;
        var clsid = typeof(ShellLink).GUID;
        var linkId = IShellLinkW.IID_Guid;
        var fileId = IPersistFile.IID_Guid;
        IShellLinkW* link = null;
        IPersistFile* file = null;
        try
        {
            if (PInvoke.CoCreateInstance(&clsid, null, CLSCTX.CLSCTX_INPROC_SERVER, &linkId, (void**)&link).Failed) return null;
            if (link->QueryInterface(&fileId, (void**)&file).Failed) return null;
            fixed (char* p = usable) file->Load(p, STGM.STGM_READ); // throws for a file that is no shortcut
            var buffer = new char[32768];
            fixed (char* to = buffer)
                if (link->GetPath(to, buffer.Length, null, 0).Failed) return null;
            return new string(buffer, 0, Math.Max(0, Array.IndexOf(buffer, '\0')));
        }
        // Load answers a damaged shortcut with an exception, of a kind that depends on the HRESULT; on a thread of our own
        // nothing may escape
        catch (Exception)
        {
            return null;
        }
        finally
        {
            if (file != null) file->Release();
            if (link != null) link->Release();
        }
    }
}
