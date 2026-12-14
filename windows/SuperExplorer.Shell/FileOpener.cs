using System.ComponentModel;
using System.Diagnostics;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.UI.Shell;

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

    /// <summary>
    /// The shell expands short names again and then gives up past the classic limit. So the program registered for the type is
    /// started directly, with the file's short (8.3) path. A program that only the shell can start (a Store app) is out of reach.
    /// </summary>
    private static string? OpenLong(string path, bool hidden)
    {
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

    private static unsafe string? OpenCommand(string extension)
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
