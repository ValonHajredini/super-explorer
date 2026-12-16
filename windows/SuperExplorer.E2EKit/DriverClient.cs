using System.IO.Pipes;
using System.Text;
using System.Text.Json;

namespace SuperExplorer.E2EKit;

/// <summary>The test's end of the app's pipe: one JSON line out, one back, one request at a time.</summary>
internal sealed class DriverClient : IDisposable
{
    private static readonly TimeSpan AnswerTimeout = TimeSpan.FromSeconds(60);
    private readonly NamedPipeClientStream pipe;
    private readonly StreamReader reader;
    private readonly StreamWriter writer;
    private readonly SemaphoreSlim turn = new(1, 1);
    private int lastId;

    private DriverClient(NamedPipeClientStream pipe)
    {
        this.pipe = pipe;
        var utf8 = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        reader = new StreamReader(pipe, utf8, false, 4096, leaveOpen: true);
        writer = new StreamWriter(pipe, utf8, 4096, leaveOpen: true) { NewLine = "\n" };
    }

    public NamedPipeClientStream Pipe => pipe;

    /// <summary>Connects to the pipe; <c>CurrentUserOnly</c> also refuses a pipe somebody else made under that name.</summary>
    public static async Task<DriverClient?> TryConnectAsync(string name)
    {
        var pipe = new NamedPipeClientStream(".", name, PipeDirection.InOut, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        try
        {
            await pipe.ConnectAsync(200);
            return new DriverClient(pipe);
        }
        catch (Exception error) when (error is TimeoutException or IOException)
        {
            await pipe.DisposeAsync();
            return null;
        }
    }

    /// <summary>Sends <paramref name="cmd"/> with the members of <paramref name="parameters"/>; answers its result.</summary>
    public async Task<JsonElement> SendAsync(string cmd, IReadOnlyDictionary<string, object?>? parameters = null)
    {
        var request = new Dictionary<string, object?>(parameters ?? new Dictionary<string, object?>()) { ["cmd"] = cmd };
        await turn.WaitAsync();
        try
        {
            request["id"] = ++lastId;
            using var limit = new CancellationTokenSource(AnswerTimeout);
            string? line;
            try
            {
                await writer.WriteLineAsync(JsonSerializer.Serialize(request).AsMemory(), limit.Token);
                await writer.FlushAsync(limit.Token);
                line = await reader.ReadLineAsync(limit.Token);
            }
            catch (OperationCanceledException)
            {
                throw new E2EException($"The app did not answer \"{cmd}\" within {AnswerTimeout.TotalSeconds:0} s: is its main thread stuck?");
            }
            if (line == null) throw new E2EException($"The app closed the pipe while answering \"{cmd}\".");
            using var answer = JsonDocument.Parse(line);
            var root = answer.RootElement;
            if (!root.GetProperty("ok").GetBoolean()) throw new E2EException($"\"{cmd}\": {root.GetProperty("error").GetString()}");
            return root.TryGetProperty("result", out var result) ? result.Clone() : default;
        }
        finally { turn.Release(); }
    }

    public void Dispose()
    {
        try
        {
            writer.Dispose();
            reader.Dispose();
        }
        catch (IOException) { }
        catch (ObjectDisposedException) { }
        pipe.Dispose();
    }
}
