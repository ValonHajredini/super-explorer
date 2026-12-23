using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.OpenFromOutside;

/// <summary>
/// One running app per user data folder. The first launch holds a mutex and listens on a pipe only this user can open; a later launch
/// sends its arguments there, waits for the answer and ends. The key is made from the user data folder, so a test's app (which has
/// a folder of its own) is never the "running app" of another test or of the developer's copy.
/// </summary>
public sealed class SingleInstance : IDisposable
{
    private static readonly TimeSpan ReadLimit = TimeSpan.FromSeconds(5);
    private static SingleInstance? held; // the mutex lives as long as the process

    private readonly Mutex mutex;
    private volatile bool closing;
    private readonly CancellationTokenSource stop = new();
    private readonly string pipeName;

    private SingleInstance(Mutex mutex, string key)
    {
        this.mutex = mutex;
        pipeName = PipeName(key);
    }

    private static string PipeName(string key) => $"SuperExplorer.Open.{Process.GetCurrentProcess().SessionId}.{key}";

    /// <summary>The first launch gets the instance; any later one gets null (and should <see cref="Send"/>).</summary>
    public static SingleInstance? TryBecomePrimary(string key)
    {
        var mutex = new Mutex(true, $@"Local\SuperExplorer.{key}", out var created);
        if (!created)
        {
            mutex.Dispose();
            return null;
        }
        return held = new SingleInstance(mutex, key);
    }

    /// <summary>
    /// This running app has begun to close: from now on it answers a hand-over "closing" and opens nothing of it, so the launch that sent it knows the folders
    /// were not taken and tries again (it becomes the app itself the moment the place is free).
    /// </summary>
    public static void BeginClosing() { if (held is { } h) h.closing = true; }

    /// <summary>
    /// The place may be taken by a copy that is closing (it holds the mutex until its process is gone), or by one that is busy: until <paramref name="total"/> is over, a short try
    /// to hand the folders over alternates with a try to become the app; the first one that works ends it. Returns the instance, or null (<paramref name="handedOver"/>
    /// says whether the running copy took the folders).
    /// </summary>
    public static SingleInstance? Acquire(string key, HandOver message, TimeSpan total, out bool handedOver)
    {
        var until = DateTime.UtcNow + total;
        handedOver = false;
        while (true)
        {
            if (TryBecomePrimary(key) is { } instance) return instance;
            if (Send(key, message, TimeSpan.FromMilliseconds(1500))) { handedOver = true; return null; }
            if (DateTime.UtcNow >= until) return null;
            Thread.Sleep(100);
        }
    }

    /// <summary>Answers hand-overs, one at a time, for as long as the process runs. <paramref name="received"/> runs on a pool thread.</summary>
    public void Listen(Action<HandOver> received) => _ = Task.Run(() => LoopAsync(received));

    private async Task LoopAsync(Action<HandOver> received)
    {
        while (!stop.IsCancellationRequested)
        {
            try
            {
                await using var pipe = new NamedPipeServerStream(
                    pipeName, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                await pipe.WaitForConnectionAsync(stop.Token);
                using var limit = CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
                limit.CancelAfter(ReadLimit);
                var line = await ReadLineAsync(pipe, limit.Token);
                if (line != null && closing)
                {
                    await pipe.WriteAsync("closing\n"u8.ToArray(), limit.Token);
                    await pipe.FlushAsync(limit.Token);
                }
                else if (line != null && HandOver.TryParse(line) is { } message)
                {
                    received(message);
                    await pipe.WriteAsync("ok\n"u8.ToArray(), limit.Token);
                    await pipe.FlushAsync(limit.Token);
                }
            }
            catch (OperationCanceledException) { }
            catch (IOException) { } // the sender went away
        }
    }

    private static async Task<string?> ReadLineAsync(Stream stream, CancellationToken token)
    {
        var bytes = new List<byte>();
        var one = new byte[1];
        while (bytes.Count <= HandOver.MaxLength * 4)
        {
            if (await stream.ReadAsync(one, token) == 0) return null;
            if (one[0] == (byte)'\n') return Encoding.UTF8.GetString([.. bytes]);
            bytes.Add(one[0]);
        }
        return null;
    }

    /// <summary>
    /// Tells the running app. True when it took the message (and said so); false when nobody answered within
    /// <paramref name="timeout"/> — a copy that is just starting is waited for.
    /// </summary>
    public static bool Send(string key, HandOver message, TimeSpan timeout)
    {
        // Connect, Write, Flush (waits until the other side has read) and the read can each block for good on a running app that
        // never answers, and none of them takes a token: the whole exchange runs on a pool thread and is given up on after the limit
        // (the thread is left to end with the process), so a caller — the installer's --quit above all — is never held.
        var exchange = Task.Run(() => Exchange(key, message, timeout));
        try { return exchange.Wait(timeout + ReadLimit + TimeSpan.FromSeconds(1)) && exchange.Result; }
        catch (AggregateException) { return false; }
    }

    private static bool Exchange(string key, HandOver message, TimeSpan timeout)
    {
        try
        {
            AllowSetForegroundWindow(-1); // the running app may come to the front for the folder this launch was for
            using var pipe = new NamedPipeClientStream(".", PipeName(key), PipeDirection.InOut, PipeOptions.CurrentUserOnly);
            pipe.Connect((int)timeout.TotalMilliseconds);
            var data = Encoding.UTF8.GetBytes(message.Encode() + "\n");
            pipe.Write(data, 0, data.Length);
            pipe.Flush();
            using var answer = new CancellationTokenSource(ReadLimit);
            return ReadLineAsync(pipe, answer.Token).GetAwaiter().GetResult() == "ok";
        }
        catch (Exception error) when (error is TimeoutException or IOException or OperationCanceledException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    public void Dispose()
    {
        stop.Cancel();
        mutex.Dispose();
    }

    [DllImport("user32.dll")]
    private static extern bool AllowSetForegroundWindow(int processId);
}
