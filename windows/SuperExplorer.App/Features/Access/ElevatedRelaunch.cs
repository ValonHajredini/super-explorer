using System.ComponentModel;
using System.Diagnostics;
using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Access;

/// <summary>
/// "Retry as administrator": starts a second copy of the app, elevated, that shows the folder (see <see cref="ElevatedLaunch"/>).
/// Only ever on the user's click. Windows asks for its consent (UAC); a "no" there is a plain answer, not an error. Under
/// <c>SE_E2E=1</c> nothing is started: the line goes to the log.
/// </summary>
public static class ElevatedRelaunch
{
    /// <summary>The number of times it was asked for (tests).</summary>
    public static int Asked { get; private set; }

    /// <summary>Null when it started or was declined by the user; else why not.</summary>
    public static string? Start(AppServices services, string folder)
    {
        Asked++;
        services.Log.Write($"elevate {folder}");
        if (services.Environment.IsE2E) return null;
        var exe = Environment.ProcessPath;
        if (exe == null) return "Super Explorer can’t start an administrator copy of itself.";
        try
        {
            Process.Start(new ProcessStartInfo(exe, ElevatedLaunch.Arguments(folder)) { UseShellExecute = true, Verb = "runas" })?.Dispose();
            return null;
        }
        catch (Win32Exception error) when (error.NativeErrorCode == 1223) { return null; } // the user said no to the prompt
        catch (Win32Exception error) { return $"Windows couldn’t start the administrator copy: {error.Message}"; }
    }
}
