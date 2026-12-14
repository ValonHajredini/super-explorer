using System.ComponentModel;
using System.Diagnostics;

namespace SuperExplorer.Shell;

/// <summary>Opens a file the way a double-click in Explorer does: the shell's default verb, in the file's default app.</summary>
public static class FileOpener
{
    /// <summary>Null when Windows took the request; otherwise the system's words for why it did not (no app for this type…).</summary>
    public static string? Open(string path)
    {
        try
        {
            using var started = Process.Start(new ProcessStartInfo(path)
            {
                UseShellExecute = true,
                WorkingDirectory = Path.GetDirectoryName(path) ?? "",
            });
            return null;
        }
        catch (Win32Exception error) { return error.Message; }
        catch (InvalidOperationException error) { return error.Message; }
        catch (IOException error) { return error.Message; }
    }
}
