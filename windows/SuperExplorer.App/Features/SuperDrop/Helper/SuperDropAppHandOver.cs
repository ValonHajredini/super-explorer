using System.Diagnostics;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Helper;

namespace SuperExplorer.App.Features.SuperDrop.Helper;

/// <summary>
/// The app's half of the hand-over (w_56 · NB3b): it holds <c>app.lock</c> for as long as it runs (so the helper is idle), waits up to three seconds for the helper
/// to leave the network before it announces, holds <c>announcing.lock</c> while it does, tells the helper at once when it opens, quits or the switch changes, and
/// starts the helper when it quits with the switch on. It owns the helper's value in the Run key: written only for a switch that is on, replaced when stale,
/// removed when the switch goes off. <b>Nothing here runs a helper for a person who did not turn it on.</b>
/// </summary>
internal static class SuperDropAppHandOver
{
    private static AppEnvironment? env;
    private static SuperDropLocks? locks;
    private static SuperDropLockFile? app, announcing;
    private static ISuperDropHelperRunValue? run;
    private static SuperDropJsonFiles? files;
    private static bool ended;

    /// <summary>Set by the feature once the service exists: lets go of the announcement before the lock is released.</summary>
    public static Func<Task>? BeforeRelease { get; set; }

    public static ISuperDropHelperRunValue RunValue => run ?? throw new InvalidOperationException("The hand-over has not begun.");
    public static bool Begun => env is not null;
    public static string? LastProblem { get; private set; }
    public static int StartedHelpers { get; private set; }
    public static bool WaitedForHelper { get; private set; }

    private static string Exe => Environment.ProcessPath ?? "";

    /// <summary>Right after this process became the one app of its user data folder: takes <c>app.lock</c>, tells the helper, brings the Run value up to date.</summary>
    public static void Begin(AppEnvironment environment)
    {
        // A start must never fail because of Super Drop: whatever goes wrong here leaves the app running (the map says why when it is opened).
        try
        {
            env = environment;
            files = new SuperDropJsonFiles(environment.UserData);
            locks = new SuperDropLocks(environment.UserData);
            run = SuperDropHelperHost.RunValueFor(environment);
            app = locks.App();
            app.Lock(2); // the app has priority: the helper only looks at this lock for an instant
            AppDomain.CurrentDomain.ProcessExit += (_, _) => End();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidOperationException or System.Security.SecurityException)
        {
            LastProblem = "Super Drop could not prepare its hand-over: " + e.GetType().Name;
            return;
        }
        // everything else of the start-up is off the thread that is about to build the windows: files, a signal, a process start can each take a second on a busy PC
        _ = Task.Run(() =>
        {
            try
            {
                SuperDropHandOverSignal.Post(environment.UserData);
                Reconcile();
                SuperDropReadyInBackground.Begin(environment);
                var switchOn = Switch.ReceiveWhenClosed;
                if (SuperDropHelperRun.StartAtLaunch(switchOn, run!.Read() is not null, SuperDropHelperProcess.IsRunning(environment.UserData))) StartHelper();
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidOperationException or System.Security.SecurityException or System.ComponentModel.Win32Exception)
            {
                LastProblem = "Super Drop could not finish its start: " + e.GetType().Name;
            }
        });
    }

    public static SuperDropBackgroundSettings Switch => files is null ? new() : SuperDropBackgroundSettings.Read(files);

    /// <summary>The Run value is what the switch says, for THIS executable (an app that was updated or moved replaces a stale value).</summary>
    public static void Reconcile()
    {
        if (run is null) return;
        var command = SuperDropHelperRun.Command(Exe);
        switch (SuperDropHelperRun.Plan(Switch.ReceiveWhenClosed, run.Read(), command))
        {
            case SuperDropHelperRun.Action.Write: LastProblem = run.Write(command); break;
            case SuperDropHelperRun.Action.Remove: LastProblem = run.Write(null); break;
        }
    }

    /// <summary>The person's choice. On: the value is written, then the helper is started; if Windows refuses the value the switch stays off and the sentence is kept.</summary>
    public static string? SetSwitch(bool on)
    {
        if (files is null || run is null || env is null) return "Super Drop is not ready.";
        var current = Switch;
        if (on)
        {
            var problem = run.Write(SuperDropHelperRun.Command(Exe));
            LastProblem = problem;
            if (problem is not null) return problem; // the switch stays off
        }
        files.Write(SuperDropBackgroundSettings.Name, (current with { ReceiveWhenClosed = on }).ToJson());
        if (!on) LastProblem = run.Write(null);
        SuperDropHandOverSignal.Post(env.UserData);
        SuperDropReadyInBackground.Refresh(on ? "switch on" : "switch off");
        if (on && !SuperDropHelperProcess.IsRunning(env.UserData)) StartHelper();
        return null;
    }

    public static void DismissLine()
    {
        if (files is null) return;
        files.Write(SuperDropBackgroundSettings.Name, (Switch with { LineDismissed = true }).ToJson());
    }

    /// <summary>
    /// Before the first announcement (§22.6 / NB3b): the helper may still hold the network name. It goes quiet within a look of the signal; the app waits for that for at most
    /// <see cref="SuperDropHandOverRules.AppWaitSeconds"/> and then announces anyway. From here on the app holds <c>announcing.lock</c> for as long as it runs.
    /// </summary>
    public static async Task WaitForQuietAsync()
    {
        if (locks is null || announcing is { IsHeld: true }) return;
        announcing ??= locks.Announcing();
        var clock = Stopwatch.StartNew();
        while (!announcing.TryLock())
        {
            WaitedForHelper = true;
            if (!SuperDropHandOverRules.AppMustWait(true, clock.Elapsed.TotalSeconds)) return;
            await Task.Delay(50);
        }
    }

    private static void StartHelper()
    {
        if (env is null) return;
        // the helper has a pipe of its own under a test: SE_SUPERDROP_HELPER_PIPE, never the app's
        var pipe = env.IsE2E ? Environment.GetEnvironmentVariable("SE_SUPERDROP_HELPER_PIPE") : null;
        var variables = new Dictionary<string, string?> { ["SE_E2E_SOCKET"] = pipe };
        if (SuperDropHelperProcess.Start(Exe, variables)) StartedHelpers++;
    }

    /// <summary>The app is leaving: both locks go BEFORE the helper is asked, and the helper takes over when the switch is on. Once.</summary>
    public static void End()
    {
        if (ended || env is null || files is null) return;
        ended = true;
        SuperDropReadyInBackground.End();
        try { BeforeRelease?.Invoke().Wait(TimeSpan.FromSeconds(2)); } catch (Exception e) when (e is AggregateException or ObjectDisposedException or InvalidOperationException) { }
        announcing?.Unlock();
        app?.Unlock();
        SuperDropHandOverSignal.Post(env.UserData);
        if (SuperDropHelperRun.StartAtQuit(Switch.ReceiveWhenClosed, SuperDropHelperProcess.IsRunning(env.UserData))) StartHelper();
    }

    /// <summary>
    /// The uninstaller's clean-up (<c>--remove-folder-handler</c>): the helper's own Run value is removed, the switch is written off and the helper is asked to leave through
    /// the signal (its rule: switch off = quit, within a look). Only what is ours; never by process name. Nothing here may stop the rest of the clean-up.
    /// </summary>
    public static void RemoveForUninstall(AppEnvironment env)
    {
        try
        {
            var files = new SuperDropJsonFiles(env.UserData);
            files.Write(SuperDropBackgroundSettings.Name, (SuperDropBackgroundSettings.Read(files) with { ReceiveWhenClosed = false }).ToJson());
            SuperDropHelperHost.RunValueFor(env).Write(null);
            SuperDropHandOverSignal.Post(env.UserData);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.Security.SecurityException) { }
    }
}
