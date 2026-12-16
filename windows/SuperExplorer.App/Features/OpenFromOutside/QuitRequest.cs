using SuperExplorer.Core;

namespace SuperExplorer.App.Features.OpenFromOutside;

/// <summary>
/// <c>SuperExplorer.exe --quit</c>: asks the running app (of this user data folder) to end, and waits until it has. The installer
/// runs it before it replaces files, so Setup never has to close a window it cannot reach. The running app saves its session, ends
/// its terminals (an update asked for this: no question about a busy one) and closes its windows, as File &gt; Exit does.
/// Nothing is ended by name or by force: only the app's own answer to its own pipe.
/// </summary>
public static class QuitRequest
{
    public const string Argument = "--quit";

    public static bool IsQuit(HandOver message) => message.Arguments.Count == 1 && message.Arguments[0] == Argument;

    /// <summary>The exit code: 0 = no app is running any more (it was not, or it ended), 1 = it did not answer or did not end in time.</summary>
    public static int Run(string key, TimeSpan? wait = null)
    {
        var limit = DateTime.UtcNow + (wait ?? TimeSpan.FromSeconds(25));
        if (SingleInstance.TryBecomePrimary(key) is { } nobody)
        {
            nobody.Dispose();
            return 0; // nothing is running
        }
        var others = OtherProcessesOfThisProgram();
        // no answer (the app is stuck): fall through to the wait, which ends the app's own processes as a last resort
        SingleInstance.Send(key, new HandOver([Argument], ""), TimeSpan.FromSeconds(3));
        var forceAt = DateTime.UtcNow + TimeSpan.FromSeconds(12);
        var forced = false;
        while (DateTime.UtcNow < limit)
        {
            // the app's mutex is let go when its process ends
            if (SingleInstance.TryBecomePrimary(key) is { } gone)
            {
                gone.Dispose();
                // its helper (the right-click menu's) ends with it; Setup must not meet it while it still holds the files
                var helpers = DateTime.UtcNow + TimeSpan.FromSeconds(5);
                while (DateTime.UtcNow < helpers && others.Any(Alive)) Thread.Sleep(100);
                return 0;
            }
            // Setup / the uninstaller cannot go on while the app holds its files: after 12 s an app that did not end is ended
            // by its process id (only a process of this very program file, found above — never by name alone)
            if (!forced && DateTime.UtcNow > forceAt)
            {
                forced = true;
                foreach (var id in others) Kill(id);
            }
            Thread.Sleep(100);
        }
        return 1;
    }

    /// <summary>The running processes of this very program file (not this one): the app and its helper.</summary>
    private static List<int> OtherProcessesOfThisProgram()
    {
        var mine = System.Diagnostics.Process.GetCurrentProcess();
        var ids = new List<int>();
        foreach (var process in System.Diagnostics.Process.GetProcessesByName(mine.ProcessName))
        {
            using (process)
            {
                try
                {
                    if (process.Id != mine.Id && string.Equals(process.MainModule?.FileName, mine.MainModule?.FileName, StringComparison.OrdinalIgnoreCase))
                        ids.Add(process.Id);
                }
                catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException) { }
            }
        }
        return ids;
    }

    private static void Kill(int id)
    {
        try { using var process = System.Diagnostics.Process.GetProcessById(id); process.Kill(true); }
        catch (Exception error) when (error is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception) { }
    }

    private static bool Alive(int id)
    {
        try { using var process = System.Diagnostics.Process.GetProcessById(id); return !process.HasExited; }
        catch (ArgumentException) { return false; }
    }
}
