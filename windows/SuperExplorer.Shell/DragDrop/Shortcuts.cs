using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.System.Com;
using Windows.Win32.UI.Shell;

namespace SuperExplorer.Shell;

/// <summary>Makes <c>.lnk</c> shortcuts, as Explorer's "Create shortcut here" does. Blocking: call off the UI thread.</summary>
public static class Shortcuts
{
    /// <summary>
    /// A shortcut to <paramref name="target"/> in <paramref name="folder"/>, named "name - Shortcut.lnk" (then "name - Shortcut (2).lnk"
    /// …), never over anything. Answers the new shortcut's path, or null and the sentence that says why not.
    /// </summary>
    public static (string? Path, string? Problem) Create(string target, string folder)
    {
        (string? Path, string? Problem) result = (null, null);
        // the shell wants a single-threaded apartment
        var thread = new Thread(() => result = Make(target, folder)) { IsBackground = true, Name = "SuperExplorer shortcut" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        return result;
    }

    private static unsafe (string? Path, string? Problem) Make(string target, string folder)
    {
        var name = PathUtil.Name(target);
        if (PathUtil.IsRoot(target)) name = name.TrimEnd('\\', ':');
        var clsid = typeof(ShellLink).GUID;
        var linkId = IShellLinkW.IID_Guid;
        var fileId = IPersistFile.IID_Guid;
        IShellLinkW* link = null;
        IPersistFile* file = null;
        try
        {
            if (PInvoke.CoCreateInstance(&clsid, null, CLSCTX.CLSCTX_INPROC_SERVER, &linkId, (void**)&link).Failed
                || link->QueryInterface(&fileId, (void**)&file).Failed)
                return (null, $"A shortcut to “{name}” couldn’t be made.");
            fixed (char* t = target) link->SetPath(t);
            var directory = PathUtil.Parent(target);
            if (!PathUtil.IsRoot(target)) fixed (char* d = directory) link->SetWorkingDirectory(d);
            for (var n = 1; n < 1000; n++)
            {
                var shortcut = PathUtil.Combine(folder, ShortcutNames.For(name, n));
                if (shortcut.Length >= PathUtil.MaxPath) return (null, $"“{name}” is in a folder whose path is too long for a shortcut.");
                if (File.Exists(shortcut) || Directory.Exists(shortcut)) continue;
                try
                {
                    fixed (char* p = shortcut) file->Save(p, true);
                }
                catch (Exception) { return (null, $"A shortcut to “{name}” couldn’t be made in “{PathUtil.Name(folder)}”."); }
                return (shortcut, null);
            }
            return (null, $"A shortcut to “{name}” couldn’t be made: there are too many in “{PathUtil.Name(folder)}”.");
        }
        catch (Exception) { return (null, $"A shortcut to “{name}” couldn’t be made."); }
        finally
        {
            if (file != null) file->Release();
            if (link != null) link->Release();
        }
    }
}
