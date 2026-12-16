using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using SuperExplorer.Core;

namespace SuperExplorer.Shell.ContextMenu;

/// <summary>
/// The app's end of the menu helper: starts it, talks to it, and ends it when it stops answering. Only the process this object
/// started (and holds) is ever ended.
/// </summary>
public sealed class MenuHostClient : IDisposable
{
    private readonly string program;
    private readonly bool seams;
    private readonly object gate = new();
    private readonly ConcurrentDictionary<int, Exchange> pending = new();
    private Process? process;
    private int sequence;

    /// <summary>
    /// The replies to one request. A shown menu is answered when built and when a line is chosen (then <see cref="LateReply"/>
    /// if Windows ran something); everything else is answered once, or twice when a chosen line was run.
    /// </summary>
    public sealed class Exchange
    {
        internal readonly TaskCompletionSource<HostReply?>[] Replies =
        [
            new(TaskCreationOptions.RunContinuationsAsynchronously),
            new(TaskCreationOptions.RunContinuationsAsynchronously),
        ];
        internal int Count;
        internal Process? Owner;
        public int Sequence { get; internal set; }
        /// <summary>The first answer; null if the helper died.</summary>
        public Task<HostReply?> First => Replies[0].Task;
        /// <summary>The second; null if the helper died.</summary>
        public Task<HostReply?> Second => Replies[1].Task;
    }

    /// <param name="program">The app's own executable, which is the helper when started with <see cref="MenuHost.Argument"/>.</param>
    public MenuHostClient(string program, bool seams)
    {
        this.program = program;
        this.seams = seams;
    }

    /// <summary>A reply after the second: a Windows line or an app has been started, or could not be.</summary>
    public event Action<HostReply>? LateReply;

    /// <summary>The helper's process id, 0 when none runs.</summary>
    public int ProcessId
    {
        get { lock (gate) return process is { HasExited: false } running ? running.Id : 0; }
    }

    [DllImport("user32.dll")]
    private static extern bool AllowSetForegroundWindow(int processId);

    /// <summary>Starts the helper if none runs, so the first right-click does not wait for it.</summary>
    public void Warm()
    {
        lock (gate)
        {
            try { Running(); }
            catch (Exception error) when (error is IOException or InvalidOperationException or System.ComponentModel.Win32Exception) { }
        }
    }

    public Exchange Send(string type, MenuRequest? menu = null, MenuChoice? choice = null, IReadOnlyList<string>? paths = null)
    {
        var exchange = new Exchange();
        lock (gate)
        {
            exchange.Sequence = ++sequence;
            pending.TryRemove(sequence - 16, out _);
            pending[exchange.Sequence] = exchange;
            try
            {
                var running = Running();
                exchange.Owner = running;
                // the menu and Windows' dialogs come up in front only if the app, which has the keyboard, allows it
                AllowSetForegroundWindow(running.Id);
                running.StandardInput.WriteLine(JsonSerializer.Serialize(
                    new HostRequest(type, exchange.Sequence) { Menu = menu, Choice = choice, Paths = paths }));
                running.StandardInput.Flush();
            }
            catch (Exception error) when (error is IOException or InvalidOperationException or System.ComponentModel.Win32Exception)
            {
                Fail(exchange);
            }
        }
        return exchange;
    }

    private Process Running()
    {
        if (process is { HasExited: false } alive) return alive;
        process?.Dispose();
        process = null;
        var start = new ProcessStartInfo(program)
        {
            UseShellExecute = false,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            StandardInputEncoding = new UTF8Encoding(false),
            StandardOutputEncoding = new UTF8Encoding(false),
            // not the folder of the app or of a file: a helper must not keep a folder in use
            WorkingDirectory = Environment.SystemDirectory,
        };
        start.ArgumentList.Add(MenuHost.Argument);
        start.ArgumentList.Add(MenuHost.ParentArgument);
        start.ArgumentList.Add(Environment.ProcessId.ToString());
        if (seams) start.ArgumentList.Add(MenuHost.SeamsArgument);
        var started = Process.Start(start) ?? throw new InvalidOperationException("The menu helper did not start.");
        process = started;
        var output = started.StandardOutput;
        new Thread(() => Read(started, output)) { IsBackground = true, Name = "menu helper" }.Start();
        return started;
    }

    private void Read(Process owner, StreamReader output)
    {
        try
        {
            while (output.ReadLine() is { } line)
            {
                HostReply? reply;
                try { reply = JsonSerializer.Deserialize<HostReply>(line); }
                catch (JsonException) { continue; } // an extension that writes to standard output
                if (reply == null || !pending.TryGetValue(reply.Seq, out var exchange)) continue;
                var at = Interlocked.Increment(ref exchange.Count) - 1;
                if (at < exchange.Replies.Length) exchange.Replies[at].TrySetResult(reply);
                else LateReply?.Invoke(reply);
            }
        }
        catch (Exception error) when (error is IOException or ObjectDisposedException or InvalidOperationException) { }
        // this helper is gone: whoever waits for it hears so
        foreach (var exchange in pending.Values)
            if (ReferenceEquals(exchange.Owner, owner)) Fail(exchange);
    }

    private void Fail(Exchange exchange)
    {
        foreach (var reply in exchange.Replies) reply.TrySetResult(null);
        pending.TryRemove(exchange.Sequence, out _);
    }

    /// <summary>Ends the helper: it stopped answering. The next request starts a new one.</summary>
    public void Restart()
    {
        lock (gate)
        {
            if (process == null) return;
            try
            {
                if (!process.HasExited) process.Kill();
                process.WaitForExit(2000);
            }
            catch (Exception error) when (error is InvalidOperationException or System.ComponentModel.Win32Exception) { }
            process.Dispose();
            process = null;
        }
    }

    public void Dispose()
    {
        lock (gate)
        {
            // closing its input ends it (after any Properties window of its own)
            try { process?.StandardInput.Close(); }
            catch (Exception error) when (error is IOException or InvalidOperationException) { }
            process?.Dispose();
            process = null;
        }
    }
}
