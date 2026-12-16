using System.Diagnostics;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Tabs;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;

namespace SuperExplorer.App.E2E;

/// <summary>
/// The in-process side of the test driver (only under <c>SE_E2E=1</c>, and not compiled into a release build). It answers JSON lines
/// on a named pipe only the current user can open: <c>ping</c>, <c>state</c>, <c>menu</c>, <c>command</c>, <c>idle</c>, <c>quit</c>,
/// and whatever features registered in <see cref="AppRegistry.TestCommands"/>. Reading the UI tree, screenshots and real input are
/// the test's side (E2EKit), through UI Automation and SendInput.
/// <para>Wire format: <c>{"id": 1, "cmd": "state"}</c> → <c>{"id": 1, "ok": true, "result": …}</c> or
/// <c>{"id": 1, "ok": false, "error": "…"}</c>.</para>
/// </summary>
internal sealed partial class E2EDriver(
    string pipeName, AppServices services, AppRegistry registry, IReadOnlyList<string> features, WindowManager manager)
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private DispatcherQueue? queue;

    /// <summary>The browser windows, each with the context of its chosen tab.</summary>
    private List<(TabWindow Window, WindowContext Context)> windows => manager.Windows.Select(w => (w, w.Context)).ToList();

    /// <summary>On the UI thread, before the first window.</summary>
    public void Start()
    {
        queue = DispatcherQueue.GetForCurrentThread();
        manager.TabCreated += RecordInput;
        NamedPipeServerStream pipe;
        try
        {
            pipe = CreatePipe(pipeName);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
        {
            // an e2e app nobody can drive is of no use to its test and would only linger: say why and leave
            services.Log.Write($"e2e: the test driver cannot listen on the pipe \"{pipeName}\": {error.Message}");
            Environment.Exit(2);
            return;
        }
        WatchParent();
        _ = Task.Run(() => ServeAsync(pipe));
    }

    /// <summary>One instance, so nobody can put another beside it; the current user only, and nobody over the network.</summary>
    private static NamedPipeServerStream CreatePipe(string name)
    {
        if (name.Contains('\\') || name.Contains('/')) throw new ArgumentException("SE_E2E_SOCKET is a pipe name, not a path");
        var me = WindowsIdentity.GetCurrent().User!;
        var security = new PipeSecurity();
        security.SetOwner(me);
        security.AddAccessRule(new PipeAccessRule(
            new SecurityIdentifier(WellKnownSidType.NetworkSid, null), PipeAccessRights.FullControl, AccessControlType.Deny));
        security.AddAccessRule(new PipeAccessRule(me, PipeAccessRights.FullControl, AccessControlType.Allow));
        return NamedPipeServerStreamAcl.Create(
            name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 0, 0, security);
    }

    /// <summary>A test process that dies cannot quit its app: the app goes when the process in <c>SE_E2E_PARENT_PID</c> does.</summary>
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
            catch (ArgumentException) { } // already gone
            catch (System.ComponentModel.Win32Exception) { return; } // not ours to watch
            using var self = Process.GetCurrentProcess();
            self.Kill();
        });
    }

    private async Task ServeAsync(NamedPipeServerStream pipe)
    {
        var utf8 = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        while (true)
        {
            try
            {
                await pipe.WaitForConnectionAsync();
                using var reader = new StreamReader(pipe, utf8, false, 4096, leaveOpen: true);
                using var writer = new StreamWriter(pipe, utf8, 4096, leaveOpen: true) { NewLine = "\n" };
                while (await reader.ReadLineAsync() is { } line)
                {
                    var (answer, then) = await HandleAsync(line);
                    await writer.WriteLineAsync(answer);
                    await writer.FlushAsync();
                    if (then != null) queue!.TryEnqueue(() => then());
                }
            }
            catch (IOException) { } // the client went away
            try { pipe.Disconnect(); }
            catch (InvalidOperationException) { }
        }
    }

    private async Task<(string Answer, Action? Then)> HandleAsync(string line)
    {
        object? id = null;
        try
        {
            using var document = JsonDocument.Parse(line);
            var request = document.RootElement.Clone();
            if (request.TryGetProperty("id", out var given)) id = given.Clone();
            var command = request.GetProperty("cmd").GetString()!;
            // a test's quit is never held back, unless it asks to be treated as the user
            if (command == "quit")
                return (Answer(id, "bye"), Environment.GetEnvironmentVariable("SE_E2E_CONFIRM_QUIT") == "1" ? () => _ = manager.ExitAsync() : manager.Exit);

            var done = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
            // "idle" answers after everything that is already waiting for the UI thread
            var priority = command == "idle" ? DispatcherQueuePriority.Low : DispatcherQueuePriority.Normal;
            var queued = queue!.TryEnqueue(priority, async () =>
            {
                // serialised here: what the result holds belongs to the UI thread
                try { done.SetResult(Answer(id, await RunAsync(command, request))); }
                catch (Exception error) { done.SetResult(Failure(id, error.Message)); }
            });
            return queued ? (await done.Task, null) : (Failure(id, "the app is closing"), null);
        }
        catch (Exception error)
        {
            return (Failure(id, error.Message), null);
        }
    }

    private static string Answer(object? id, object? result) => JsonSerializer.Serialize(new { id, ok = true, result }, Json);

    private static string Failure(object? id, string error) => JsonSerializer.Serialize(new { id, ok = false, error }, Json);

    private async Task<object?> RunAsync(string command, JsonElement request)
    {
        switch (command)
        {
            case "ping": return "pong";
            case "idle": return "idle";
            case "state": return State(request.TryGetProperty("light", out var light) && light.ValueKind == JsonValueKind.True);
            case "menu": return await MenuAsync(request);
            case "command": return await CommandAsync(request);
        }
        if (registry.TestCommands[command] is { } test) return await test.Run(Target(request).Context, request);
        throw new InvalidOperationException($"unknown command '{command}'");
    }

    /// <summary>The window a request means: <c>"window": &lt;index&gt;</c>, else the first.</summary>
    private (TabWindow Window, WindowContext Context) Target(JsonElement request)
    {
        var index = request.TryGetProperty("window", out var given) ? given.GetInt32() : 0;
        if (index < 0 || index >= windows.Count) throw new InvalidOperationException($"no window {index}");
        return windows[index];
    }
}
