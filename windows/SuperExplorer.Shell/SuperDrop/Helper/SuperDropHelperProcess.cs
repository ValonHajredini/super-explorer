using System.Diagnostics;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop.Helper;

/// <summary>Starting the helper and asking whether one runs. Only ever the one this copy of the app owns: by the lock it holds, never by name.</summary>
public static class SuperDropHelperProcess
{
    /// <summary>Is a helper of this user data folder running now? (It holds <c>helper.lock</c> for its whole life.)</summary>
    public static bool IsRunning(string userData) => new SuperDropLocks(userData).Helper().IsHeldByAnother();

    /// <summary>
    /// Starts <c>SuperExplorer.exe --superdrop-helper</c>. Through the shell, so it inherits the environment (a test's variables, so the helper is the same computer) but
    /// NOT the app's standard handles: a helper that outlives the app must never hold a pipe the app's parent is waiting on. A second helper leaves at once (its lock).
    /// </summary>
    public static bool Start(string exePath, IReadOnlyDictionary<string, string?>? environment)
    {
        try
        {
            var saved = new Dictionary<string, string?>();
            foreach (var (name, value) in environment ?? new Dictionary<string, string?>())
            {
                saved[name] = Environment.GetEnvironmentVariable(name);
                Environment.SetEnvironmentVariable(name, value);
            }
            try
            {
                using var process = Process.Start(new ProcessStartInfo(exePath, SuperDropHelperRun.Argument) { UseShellExecute = true, WindowStyle = ProcessWindowStyle.Hidden });
                return process is not null;
            }
            finally { foreach (var (name, value) in saved) Environment.SetEnvironmentVariable(name, value); }
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { return false; }
    }
}
