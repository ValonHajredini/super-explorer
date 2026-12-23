using System.Diagnostics;
using System.Text.Json;

namespace SuperExplorer.E2EKit;

/// <summary>
/// The Super Drop tray helper (<c>SuperExplorer.exe --superdrop-helper</c>), seen from a test: started on purpose (<see cref="LaunchAsync"/>) or found by the pipe name a
/// test handed to the app that started it (<see cref="AttachAsync"/>, <c>SE_SUPERDROP_HELPER_PIPE</c>). It is driven through its own pipe (<c>state</c>, <c>menu</c>, <c>press</c>…).
/// Only its own process id is ever ended, and a helper that was attached to is ended by the pid it reports.
/// </summary>
public sealed class SuperDropHelperApp : IAsyncDisposable
{
    private readonly Process? process;
    private readonly DriverClient driver;
    private readonly SlotLock? slot;
    private int pid;
    private bool gone;

    private SuperDropHelperApp(Process? process, DriverClient driver, SlotLock? slot, string pipeName, int pid)
    {
        this.process = process;
        this.driver = driver;
        this.slot = slot;
        PipeName = pipeName;
        this.pid = pid;
    }

    public string PipeName { get; }
    /// <summary>The helper's process id (from its own answer).</summary>
    public int ProcessId => pid;

    /// <summary>A name for a helper's pipe, to give to an app (as <c>SE_SUPERDROP_HELPER_PIPE</c>) that will start it.</summary>
    public static string NewPipeName() => $"se-helper-{Guid.NewGuid():N}";

    /// <summary>Starts the helper itself with the same user data, home and Super Drop environment as an app (<paramref name="env"/>). Waits for a test slot.</summary>
    public static async Task<SuperDropHelperApp> LaunchAsync(string userData, string home, IReadOnlyDictionary<string, string>? env = null, TimeSpan? timeout = null)
    {
        var exe = AppLocator.AppPath();
        if (!AppLocator.HasTestSeams(exe)) throw new E2EException($"{exe} is a release build: it ignores SE_E2E. Build with build.ps1 e2e.");
        var slot = await SlotLock.AcquireAsync();
        var pipe = NewPipeName();
        Process? process = null;
        try
        {
            var start = new ProcessStartInfo(exe, "--superdrop-helper") { UseShellExecute = false };
            foreach (var inherited in start.Environment.Keys.Where(k => k.StartsWith("SE_", StringComparison.OrdinalIgnoreCase)).ToList()) start.Environment.Remove(inherited);
            start.Environment["SE_E2E"] = "1";
            start.Environment["SE_E2E_SOCKET"] = pipe;
            start.Environment["SE_E2E_PARENT_PID"] = Environment.ProcessId.ToString();
            start.Environment["SE_HOME"] = home;
            start.Environment["SE_USER_DATA"] = userData;
            foreach (var (key, value) in env ?? new Dictionary<string, string>()) start.Environment[key] = value;
            process = Process.Start(start) ?? throw new E2EException("The helper did not start.");
            var driver = await WaitForPipeAsync(pipe, process, timeout ?? TimeSpan.FromSeconds(20));
            var helper = new SuperDropHelperApp(process, driver, slot, pipe, process.Id);
            await helper.StateAsync();
            return helper;
        }
        catch
        {
            if (process is { HasExited: false }) { try { process.Kill(); } catch (InvalidOperationException) { } }
            slot.Dispose();
            throw;
        }
    }

    /// <summary>Connects to a helper that something else started (an app quitting with the switch on), by the pipe name the test gave that app.</summary>
    public static async Task<SuperDropHelperApp> AttachAsync(string pipeName, TimeSpan? timeout = null)
    {
        var driver = await WaitForPipeAsync(pipeName, null, timeout ?? TimeSpan.FromSeconds(20));
        var helper = new SuperDropHelperApp(null, driver, null, pipeName, 0);
        helper.pid = (await helper.StateAsync()).GetProperty("pid").GetInt32();
        return helper;
    }

    private static async Task<DriverClient> WaitForPipeAsync(string pipe, Process? process, TimeSpan timeout)
    {
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < timeout)
        {
            if (process is { HasExited: true }) throw new E2EException($"The helper ended while starting (exit code {process.ExitCode}).");
            if (await DriverClient.TryConnectAsync(pipe) is { } driver) return driver;
            await Task.Delay(100);
        }
        throw new E2EException($"The helper's pipe \"{pipe}\" did not answer within {timeout.TotalSeconds:0} s.");
    }

    public Task<JsonElement> SendAsync(string cmd, IReadOnlyDictionary<string, object?>? parameters = null) => driver.SendAsync(cmd, parameters);
    public Task<JsonElement> StateAsync() => driver.SendAsync("state");
    /// <summary>The tray menu's lines (id, text, enabled, kind).</summary>
    public Task<JsonElement> MenuAsync() => driver.SendAsync("menu");
    /// <summary>Chooses a line of the tray menu without opening it (a popup menu is modal): <c>accept:&lt;id&gt;</c>, <c>decline:&lt;id&gt;</c>, <c>open-app</c>, <c>open-settings</c>, <c>turn-off</c>.</summary>
    public Task<JsonElement> PressAsync(string id) => driver.SendAsync("press", new Dictionary<string, object?> { ["line"] = id });
    public Task<JsonElement> PretendUpdatedAsync() => driver.SendAsync("pretend-updated");

    /// <summary>Polls the helper's state until <paramref name="condition"/> holds.</summary>
    public async Task<JsonElement> WaitUntilAsync(string what, Func<JsonElement, bool> condition, TimeSpan? timeout = null)
    {
        var limit = timeout ?? TimeSpan.FromSeconds(15);
        var clock = Stopwatch.StartNew();
        JsonElement state;
        while (true)
        {
            state = await StateAsync();
            if (condition(state)) return state;
            if (clock.Elapsed > limit) throw new E2EException($"Timed out after {limit.TotalSeconds:0} s waiting for the helper: {what}. State: {state}");
            await Task.Delay(100);
        }
    }

    /// <summary>Waits for the helper's process to end by itself (it ended by pid, never by name).</summary>
    public async Task<bool> WaitForExitAsync(TimeSpan timeout)
    {
        if (gone) return true;
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < timeout)
        {
            if (!Alive()) { gone = true; return true; }
            await Task.Delay(50);
        }
        return false;
    }

    private bool Alive()
    {
        if (process is not null) return !process.HasExited;
        if (pid == 0) return false;
        try { using var p = Process.GetProcessById(pid); return !p.HasExited; }
        catch (ArgumentException) { return false; }
    }

    /// <summary>Asks the helper to end (as the app does), and ends the process by its id if it is still there after 5 s.</summary>
    public async Task QuitAsync()
    {
        if (gone) return;
        try { if (Alive()) await driver.SendAsync("quit"); }
        catch (E2EException) { }
        if (!await WaitForExitAsync(TimeSpan.FromSeconds(5)) && pid != 0)
        {
            try { using var p = Process.GetProcessById(pid); p.Kill(); } catch (Exception e) when (e is ArgumentException or InvalidOperationException) { }
            await WaitForExitAsync(TimeSpan.FromSeconds(5));
        }
        gone = true;
    }

    /// <summary>The process is not there: true for a helper that has ended (by id).</summary>
    public bool HasExited => !Alive();

    public async ValueTask DisposeAsync()
    {
        await QuitAsync();
        driver.Dispose();
        process?.Dispose();
        slot?.Dispose();
    }
}
