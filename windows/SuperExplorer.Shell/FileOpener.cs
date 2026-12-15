using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.Shell;
using Windows.Win32.UI.Shell.Common;

namespace SuperExplorer.Shell;

/// <summary>Opens a file the way a double-click in Explorer does: the shell's default verb, in the file's default app.</summary>
public static class FileOpener
{
    /// <summary>Null when Windows took the request; otherwise the system's words for why it did not (no app for this type…).</summary>
    public static string? Open(string path) => Open(path, ProcessWindowStyle.Normal);

    internal static string? Open(string path, ProcessWindowStyle window)
    {
        try
        {
            if (path.Length >= PathUtil.MaxPath) return OpenLong(path, hidden: window == ProcessWindowStyle.Hidden);
            using var started = Process.Start(new ProcessStartInfo(path)
            {
                UseShellExecute = true,
                WorkingDirectory = Path.GetDirectoryName(path) ?? "",
                WindowStyle = window,
            });
            return null;
        }
        catch (Win32Exception error) { return error.Message; }
        catch (InvalidOperationException error) { return error.Message; }
        catch (IOException error) { return error.Message; }
    }

    private const string TooLong = "Its path is too long for Windows to open it. Move it to a folder with a shorter path.";
    private const int FileNotFound = 2, PathNotFound = 3, NoAssociation = 1155;

    /// <summary>
    /// <see cref="Process.Start(ProcessStartInfo)"/> does not get a long path to its app, so the shell is given the item itself
    /// (its item ID list): it starts whatever is registered, a Store app too. What it still refuses is a program or a script,
    /// whose own path would have to be started: those are started with the file's short (8.3) path.
    /// </summary>
    private static string? OpenLong(string path, bool hidden)
    {
        var (error, _) = OpenItem(path, hidden);
        if (error == 0) return null;
        // gone, or nothing to open it with: the system's words, the length is not the trouble
        if (error is FileNotFound or PathNotFound or NoAssociation) return new Win32Exception(error).Message;
        if (ForShell(path) is not { } shorter) return TooLong;
        if (OpenCommand(Path.GetExtension(path)) is not { } command) return TooLong;
        var (program, arguments) = Fill(command, shorter);
        using var started = Process.Start(new ProcessStartInfo(program, arguments)
        {
            UseShellExecute = false,
            WorkingDirectory = Path.GetDirectoryName(shorter) ?? "",
            CreateNoWindow = hidden,
        });
        return null;
    }

    /// <summary>
    /// The default verb on the item <paramref name="path"/> names, on a thread of its own (the shell's handlers want a single
    /// threaded apartment). Error 0 when the shell took it; the process id is 0 when the shell started no process we are told of.
    /// </summary>
    internal static (int Error, int ProcessId) OpenItem(string path, bool hidden)
    {
        (int, int) result = default;
        var thread = new Thread(() => result = Execute(path, hidden));
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        return result;
    }

    private static unsafe (int Error, int ProcessId) Execute(string path, bool hidden)
    {
        ITEMIDLIST* item = null;
        var parsed = ItemIdList(path, &item);
        if (parsed.Failed) return (parsed.Value & 0xFFFF, 0);
        try
        {
            var info = new SHELLEXECUTEINFOW
            {
                cbSize = (uint)sizeof(SHELLEXECUTEINFOW),
                // NOASYNC: this thread ends right after the call
                fMask = PInvoke.SEE_MASK_IDLIST | PInvoke.SEE_MASK_NOASYNC | PInvoke.SEE_MASK_FLAG_NO_UI | PInvoke.SEE_MASK_NOCLOSEPROCESS,
                nShow = hidden ? 0 : 1, // SW_HIDE, SW_SHOWNORMAL
                lpIDList = item,
            };
            if (!PInvoke.ShellExecuteEx(ref info)) return (Marshal.GetLastPInvokeError(), 0);
            if (info.hProcess.IsNull) return (0, 0);
            var id = (int)PInvoke.GetProcessId(info.hProcess);
            PInvoke.CloseHandle(info.hProcess);
            return (0, id);
        }
        finally
        {
            PInvoke.CoTaskMemFree(item);
        }
    }

    /// <summary>The shell's item ID list for a path, or 0; the caller frees it with <c>CoTaskMemFree</c>.</summary>
    internal static unsafe nint ItemIdListOf(string path)
    {
        ITEMIDLIST* item = null;
        return ItemIdList(path, &item).Failed ? 0 : (nint)item;
    }

    /// <summary>
    /// The shell's own name for a file at any length: the root is parsed, then one name at a time inside the folder before it.
    /// Parsing the whole path at once fails past the classic limit on a share. None of it takes the <c>\\?\</c> prefix.
    /// </summary>
    private static unsafe HRESULT ItemIdList(string path, ITEMIDLIST** item)
    {
        var root = PathUtil.RootOf(path);
        uint attributes;
        HRESULT result;
        fixed (char* name = root)
            result = PInvoke.SHParseDisplayName(name, null, item, 0, &attributes);
        foreach (var part in path[root.Length..].Split('\\', StringSplitOptions.RemoveEmptyEntries))
        {
            if (result.Failed) break;
            var iid = IShellFolder.IID_Guid;
            void* bound;
            result = PInvoke.SHBindToObject(null, *item, null, &iid, &bound);
            if (result.Failed) break;
            var folder = (IShellFolder*)bound;
            ITEMIDLIST* child = null;
            fixed (char* name = part)
                result = folder->ParseDisplayName(default, null, name, null, &child, null);
            folder->Release();
            if (result.Failed) break;
            var whole = PInvoke.ILCombine(*item, child);
            PInvoke.CoTaskMemFree(child);
            PInvoke.CoTaskMemFree(*item);
            *item = whole;
        }
        if (result.Failed)
        {
            PInvoke.CoTaskMemFree(*item);
            *item = null;
        }
        return result;
    }

    /// <summary>A registered open command (<c>"C:\…\app.exe" "%1"</c>) as the program to start and its arguments for one file.</summary>
    internal static (string Program, string Arguments) Fill(string command, string file)
    {
        var text = command.Trim();
        int end;
        if (text.StartsWith('"')) end = text.IndexOf('"', 1) + 1;
        else
        {
            var exe = text.IndexOf(".exe", StringComparison.OrdinalIgnoreCase);
            end = exe >= 0 ? exe + 4 : text.IndexOf(' ');
        }
        if (end <= 0) end = text.Length;
        var program = text[..end].Trim('"');
        var arguments = text[end..].Trim().Replace("%*", "").Trim();
        var named = false;
        foreach (var mark in new[] { "%1", "%L", "%l" })
        {
            named |= program.Contains(mark) || arguments.Contains(mark);
            program = program.Replace(mark, file);
            arguments = arguments.Replace(mark, file);
        }
        if (!named) arguments = $"{arguments} \"{file}\"".Trim();
        return (program, arguments);
    }

    internal static unsafe string? OpenCommand(string extension)
    {
        if (extension.Length == 0) return null;
        var buffer = new char[4096];
        var length = (uint)buffer.Length;
        fixed (char* kind = extension)
        fixed (char* verb = "open")
        fixed (char* to = buffer)
            if (PInvoke.AssocQueryString(ASSOCF.ASSOCF_NONE, ASSOCSTR.ASSOCSTR_COMMAND, kind, verb, to, &length).Failed) return null;
        var command = new string(buffer, 0, Math.Max(0, Array.IndexOf(buffer, '\0')));
        return command.Length == 0 ? null : Environment.ExpandEnvironmentVariables(command);
    }

    /// <summary>
    /// A path under the classic limit for one past it, made of the short (8.3) names. Null when even that is too long, which is so
    /// on a volume that keeps no short names.
    /// </summary>
    internal static unsafe string? ForShell(string path)
    {
        if (path.Length < PathUtil.MaxPath) return path;
        var buffer = new char[32768];
        uint length;
        fixed (char* from = PathUtil.Extended(path))
        fixed (char* to = buffer)
            length = PInvoke.GetShortPathName(from, to, (uint)buffer.Length);
        if (length == 0 || length >= buffer.Length) return null;
        var shorter = PathUtil.Normalize(new string(buffer, 0, (int)length));
        return shorter.Length < PathUtil.MaxPath ? shorter : null;
    }
}
