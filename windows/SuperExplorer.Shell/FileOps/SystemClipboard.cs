using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.System.Memory;

namespace SuperExplorer.Shell;

/// <summary>
/// The Windows clipboard, in the two formats Explorer reads and writes: <c>CF_HDROP</c> (the files) and "Preferred DropEffect"
/// (copy or cut). Call from a thread with a message loop (the UI thread).
/// </summary>
public sealed class SystemClipboard : IFileClipboard
{
    private const uint CfHDrop = 15;
    private const string DropEffectName = "Preferred DropEffect";

    public long Sequence => PInvoke.GetClipboardSequenceNumber();

    public unsafe ClipboardFiles? Read()
    {
        if (!Open(default)) return null;
        try
        {
            var drop = PInvoke.GetClipboardData(CfHDrop);
            if (drop.IsNull) return null;
            var paths = FilesOf((nint)drop.Value);
            if (paths.Count == 0) return null;
            var cut = false;
            var effect = PInvoke.GetClipboardData(Format());
            if (!effect.IsNull)
            {
                var memory = new HGLOBAL(effect.Value);
                var data = PInvoke.GlobalLock(memory);
                if (data != null)
                {
                    if (PInvoke.GlobalSize(memory) >= 4) cut = DropFiles.IsCut(*(uint*)data);
                    PInvoke.GlobalUnlock(memory);
                }
            }
            return new ClipboardFiles(paths, cut);
        }
        finally { PInvoke.CloseClipboard(); }
    }

    /// <summary>The paths in an <c>HDROP</c>, read by the shell's own reader.</summary>
    internal static unsafe IReadOnlyList<string> FilesOf(nint drop)
    {
        var handle = new Windows.Win32.UI.Shell.HDROP((void*)drop);
        var count = PInvoke.DragQueryFile(handle, 0xFFFFFFFF, default, 0);
        var paths = new List<string>((int)count);
        for (uint i = 0; i < count; i++)
        {
            var length = PInvoke.DragQueryFile(handle, i, default, 0);
            var buffer = new char[length + 1];
            fixed (char* p = buffer)
            {
                PInvoke.DragQueryFile(handle, i, p, length + 1);
                paths.Add(new string(p, 0, (int)length));
            }
        }
        return paths;
    }

    public void Write(ClipboardFiles files) =>
        Set([(CfHDrop, DropFiles.Build(files.Paths)), (Format(), BitConverter.GetBytes(DropFiles.Effect(files.Cut)))]);

    public void Clear() => Set([]);

    private static unsafe uint Format()
    {
        fixed (char* name = DropEffectName) return PInvoke.RegisterClipboardFormat(name);
    }

    private static bool Open(HWND owner)
    {
        // another program may hold it for a moment
        for (var attempt = 0; attempt < 10; attempt++)
        {
            if (PInvoke.OpenClipboard(owner)) return true;
            Thread.Sleep(20);
        }
        return false;
    }

    private static unsafe void Set(IReadOnlyList<(uint Format, byte[] Data)> formats)
    {
        // a clipboard opened without a window has no owner, and then takes no data: a message-only window of our own
        HWND owner;
        fixed (char* kind = "STATIC")
            owner = PInvoke.CreateWindowEx(default, kind, null, default, 0, 0, 0, 0, HWND.HWND_MESSAGE, default, default, null);
        if (owner.IsNull) throw new IOException("The clipboard couldn’t be written.");
        try
        {
            if (!Open(owner)) throw new IOException("Another program is holding the clipboard. Try again.");
            try
            {
                if (!PInvoke.EmptyClipboard()) throw new IOException("The clipboard couldn’t be emptied.");
                foreach (var (format, data) in formats)
                {
                    var memory = PInvoke.GlobalAlloc(GLOBAL_ALLOC_FLAGS.GMEM_MOVEABLE, (nuint)data.Length);
                    if (memory.IsNull) throw new IOException("There isn’t enough memory for the clipboard.");
                    Marshal.Copy(data, 0, (nint)PInvoke.GlobalLock(memory), data.Length);
                    PInvoke.GlobalUnlock(memory);
                    // the clipboard owns the memory once it takes it
                    if (PInvoke.SetClipboardData(format, new HANDLE(memory.Value)).IsNull)
                    {
                        PInvoke.GlobalFree(memory);
                        PInvoke.EmptyClipboard(); // files without their "cut" mark would be half a truth
                        throw new IOException("The clipboard couldn’t be written.");
                    }
                }
            }
            finally { PInvoke.CloseClipboard(); }
        }
        finally { PInvoke.DestroyWindow(owner); }
    }
}
