using Microsoft.Win32;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.System.Com;
using Windows.Win32.UI.Shell;
using Windows.Win32.UI.Shell.PropertiesSystem;

namespace SuperExplorer.Shell;

/// <summary>
/// Windows' own preview of a file (<c>IPreviewHandler</c>: the handler Explorer's preview pane uses — Office, RTF, and every installed
/// type that registers one) drawn in a child window of ours. Peek (w_37) falls back to it for the types no preview-pane renderer claims.
/// All calls are made on the UI thread (a single-threaded apartment); most handlers run in their own process (<c>prevhost.exe</c>), so
/// a handler that fails or crashes costs the picture, never the app.
/// </summary>
public sealed unsafe class PreviewHandlerHost : IDisposable
{
    private readonly HWND container;
    private IPreviewHandler* handler;
    private bool disposed;

    private PreviewHandlerHost(HWND container, IPreviewHandler* handler, Guid clsid, string name)
    {
        this.container = container;
        this.handler = handler;
        Clsid = clsid;
        Name = name;
    }

    /// <summary>Has the handler made a window of its own inside ours (it draws there)? A handler that is hosted but drew nothing says false.</summary>
    public bool HasDrawn => !disposed && !PInvoke.FindWindowEx(container, default, (string?)null, null).IsNull;

    public Guid Clsid { get; }
    /// <summary>The handler's name as the registry has it ("Windows RTF Previewer"); "" when it has none.</summary>
    public string Name { get; }
    /// <summary>The window the handler draws in (a child of the parent given to <see cref="TryCreate"/>).</summary>
    public nint Window => (nint)container.Value;

    /// <summary>The registered preview handler of a file's type, or null (none, or a type that must never be handed to one).</summary>
    public static Guid? FindHandler(string path)
    {
        var extension = Path.GetExtension(path);
        if (PeekRules.NeverUsesHandler(extension)) return null;
        try
        {
            var progId = ReadDefault(extension);
            var perceived = ReadValue(@"SystemFileAssociations\" + extension.ToLowerInvariant(), "PerceivedType")
                ?? ReadValue(extension, "PerceivedType");
            foreach (var key in PeekRules.HandlerKeys(extension, progId, perceived))
                if (PeekRules.ParseClsid(ReadDefault(key)) is { } clsid) return clsid;
        }
        catch (Exception error) when (error is System.Security.SecurityException or UnauthorizedAccessException or IOException or ArgumentException) { }
        return null;
    }

    private static string? ReadDefault(string key)
    {
        using var opened = Registry.ClassesRoot.OpenSubKey(key);
        return opened?.GetValue("") as string;
    }

    private static string? ReadValue(string key, string name)
    {
        using var opened = Registry.ClassesRoot.OpenSubKey(key);
        return opened?.GetValue(name) as string;
    }

    /// <summary>
    /// Makes the handler for <paramref name="path"/> and shows its preview in a new child window of <paramref name="parent"/> at
    /// <paramref name="bounds"/> (client pixels of the parent). Null when there is no handler or it will not load the file.
    /// </summary>
    public static PreviewHandlerHost? TryCreate(string path, nint parent, int x, int y, int width, int height)
    {
        if (FindHandler(path) is not { } clsid || parent == 0) return null;
        HWND child = default;
        IPreviewHandler* handler = null;
        try
        {
            // a plain child window the handler fills; the parent clips its siblings (the XAML island) out of it
            child = PInvoke.CreateWindowEx(
                default, "STATIC", null, (Windows.Win32.UI.WindowsAndMessaging.WINDOW_STYLE)(0x40000000 | 0x10000000 | 0x02000000 | 0x04000000),
                x, y, Math.Max(1, width), Math.Max(1, height), (HWND)parent, default, default, null);
            if (child.IsNull) return null;

            var iid = IPreviewHandler.IID_Guid;
            var id = clsid;
            // a local server first (the surrogate the registry names), in-process for handlers that live in a DLL
            if (PInvoke.CoCreateInstance(&id, null, CLSCTX.CLSCTX_LOCAL_SERVER | CLSCTX.CLSCTX_INPROC_SERVER, &iid, (void**)&handler).Failed || handler == null)
            {
                PInvoke.DestroyWindow(child);
                return null;
            }
            if (!Initialise(handler, path))
            {
                handler->Release();
                PInvoke.DestroyWindow(child);
                return null;
            }
            var rect = new RECT { left = 0, top = 0, right = Math.Max(1, width), bottom = Math.Max(1, height) };
            handler->SetWindow(child, &rect); // these throw for a handler that refuses
            handler->DoPreview();
            return new PreviewHandlerHost(child, handler, clsid, HandlerName(clsid));
        }
        // a handler is third-party code: any failure of its is only "no preview"
        catch (Exception)
        {
            if (handler != null) { try { handler->Unload(); } catch (Exception) { } handler->Release(); }
            if (!child.IsNull) PInvoke.DestroyWindow(child);
            return null;
        }
    }

    private static string HandlerName(Guid clsid)
    {
        try { return ReadDefault(@"CLSID\{" + clsid.ToString().ToUpperInvariant() + "}") ?? ""; }
        catch (Exception) { return ""; }
    }

    /// <summary>The handler asks for the file in one of three ways; the stream is preferred (it never locks the file), then the path, then an item.</summary>
    private static bool Initialise(IPreviewHandler* handler, string path)
    {
        var usable = FileOpener.ForShell(path) ?? path;
        var streamId = IInitializeWithStream.IID_Guid;
        IInitializeWithStream* withStream = null;
        if (handler->QueryInterface(&streamId, (void**)&withStream).Succeeded && withStream != null)
        {
            try
            {
                IStream* stream = null;
                fixed (char* p = usable)
                    if (PInvoke.SHCreateStreamOnFileEx(p, 0 /* STGM_READ */ | 0x40 /* STGM_SHARE_DENY_NONE */, 0, false, null, &stream).Failed || stream == null) return false;
                try { withStream->Initialize(stream, 0); return true; }
                finally { stream->Release(); }
            }
            finally { withStream->Release(); }
        }
        var fileId = IInitializeWithFile.IID_Guid;
        IInitializeWithFile* withFile = null;
        if (handler->QueryInterface(&fileId, (void**)&withFile).Succeeded && withFile != null)
        {
            try { fixed (char* p = usable) withFile->Initialize(p, 0); return true; }
            finally { withFile->Release(); }
        }
        var itemId = IInitializeWithItem.IID_Guid;
        IInitializeWithItem* withItem = null;
        if (handler->QueryInterface(&itemId, (void**)&withItem).Succeeded && withItem != null)
        {
            try
            {
                var shellItem = Windows.Win32.UI.Shell.IShellItem.IID_Guid;
                Windows.Win32.UI.Shell.IShellItem* item = null;
                fixed (char* p = usable)
                    if (PInvoke.SHCreateItemFromParsingName(p, null, &shellItem, (void**)&item).Failed || item == null) return false;
                try { withItem->Initialize(item, 0); return true; }
                finally { item->Release(); }
            }
            finally { withItem->Release(); }
        }
        return false;
    }

    /// <summary>Moves and resizes the picture (client pixels of the parent).</summary>
    public void SetBounds(int x, int y, int width, int height)
    {
        if (disposed || handler == null) return;
        width = Math.Max(1, width);
        height = Math.Max(1, height);
        PInvoke.SetWindowPos(container, default(HWND), x, y, width, height, Windows.Win32.UI.WindowsAndMessaging.SET_WINDOW_POS_FLAGS.SWP_NOACTIVATE);
        var rect = new RECT { left = 0, top = 0, right = width, bottom = height };
        try { handler->SetRect(&rect); }
        catch (Exception) { }
    }

    /// <summary>Hides or shows the picture (a child window is in front of everything XAML draws, so it must go before a menu or dialog).</summary>
    public void SetVisible(bool visible)
    {
        if (disposed) return;
        PInvoke.ShowWindow(container, visible ? Windows.Win32.UI.WindowsAndMessaging.SHOW_WINDOW_CMD.SW_SHOWNA : Windows.Win32.UI.WindowsAndMessaging.SHOW_WINDOW_CMD.SW_HIDE);
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        if (handler != null)
        {
            try { handler->Unload(); } catch (Exception) { }
            try { handler->Release(); } catch (Exception) { }
            handler = null;
        }
        PInvoke.DestroyWindow(container);
    }
}
