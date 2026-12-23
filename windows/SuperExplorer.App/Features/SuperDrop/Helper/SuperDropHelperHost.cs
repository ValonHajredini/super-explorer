using System.Diagnostics;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Helper;

namespace SuperExplorer.App.Features.SuperDrop.Helper;

/// <summary>
/// <c>SuperExplorer.exe --superdrop-helper</c> (w_56): no window, no WinUI start-up: a Win32 message loop with a tray icon. Decided in <c>Program.Main</c> after the
/// environment is read and before the single-instance step, so it is small and quick; it has a mutex of its own per user data folder (a second helper leaves at
/// once, and so does one that finds the switch off).
/// </summary>
internal static class SuperDropHelperHost
{
    [System.Runtime.InteropServices.DllImport("kernel32.dll")] private static extern uint SetErrorMode(uint mode);

    public static ISuperDropHelperRunValue RunValueFor(AppEnvironment env) => env.IsE2E ? new SuperDropFileRunValue(env.UserData) : new SuperDropRunKeyValue();

    public static int Run(AppEnvironment env)
    {
        SetErrorMode(0x0001 | 0x0002 | 0x8000); // no "program has stopped working" box
        using var mutex = new Mutex(true, SuperDropHandOverNames.HelperMutex(env.UserData), out var first);
        if (!first) return 0; // a helper of this user data folder already runs
        var exe = Environment.ProcessPath ?? "";
        // the person said no (or never said yes): nothing to show, nothing to start
        if (!SuperDropBackgroundSettings.Read(new SuperExplorer.Shell.SuperDrop.SuperDropJsonFiles(env.UserData)).ReceiveWhenClosed) return 0;
        using var tray = new SuperDropTrayIcon(exe);
        var controller = new SuperDropHelperController(env, tray, RunValueFor(env), exe);
        if (!controller.Start()) return 0;
#if SE_TEST_SEAMS
        if (env.IsE2E && env.E2ESocketPath is { } pipe) SuperExplorer.App.E2E.SuperDropHelperPipe.Start(pipe, controller, tray);
        if (env.IsE2E) WatchParent();
#endif
        return tray.Run();
    }

#if SE_TEST_SEAMS
    /// <summary>A test process that dies cannot quit its helper: the helper goes when the process in <c>SE_E2E_PARENT_PID</c> does.</summary>
    private static void WatchParent()
    {
        if (!int.TryParse(Environment.GetEnvironmentVariable("SE_E2E_PARENT_PID"), out var parent)) return;
        _ = Task.Run(async () =>
        {
            try
            {
                using var process = Process.GetProcessById(parent);
                await process.WaitForExitAsync();
            }
            catch (ArgumentException) { }
            catch (System.ComponentModel.Win32Exception) { return; }
            Environment.Exit(3);
        });
    }
#endif
}
