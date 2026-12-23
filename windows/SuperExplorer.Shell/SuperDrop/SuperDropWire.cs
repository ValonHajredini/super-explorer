using System.Buffers.Binary;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

internal enum WireKind { Message, Data, Malformed, Closed, Broken }

/// <summary>One thing a line delivered: a message (with its JSON text, for the records), a piece of a file, or the end of the line.</summary>
internal sealed class WireItem
{
    public required WireKind Kind { get; init; }
    public SuperDropMessage? Message { get; init; }
    public string? Json { get; init; }
    public ulong Offset { get; init; }
    /// <summary>A data frame's payload: the 8 offset bytes, then the file's bytes (kept whole so a 1 MiB piece is not copied).</summary>
    public byte[]? Payload { get; init; }
    public ReadOnlyMemory<byte> Bytes => Payload is null ? ReadOnlyMemory<byte>.Empty : Payload.AsMemory(8);
}

internal static class SuperDropWire
{
    public static async Task<WireItem> ReadAsync(SuperDropTlsLine line, CancellationToken cancel)
    {
        try
        {
            var frame = await line.ReadFrameAsync(cancel).ConfigureAwait(false);
            if (frame.Type == SuperDropRawFrame.Control)
            {
                var decoded = SuperDropMessages.Decode(frame.Payload);
                return decoded.Message is null
                    ? new WireItem { Kind = WireKind.Malformed }
                    : new WireItem { Kind = WireKind.Message, Message = decoded.Message, Json = System.Text.Encoding.UTF8.GetString(frame.Payload) };
            }
            if (frame.Payload.Length <= 8) return new WireItem { Kind = WireKind.Malformed };
            return new WireItem { Kind = WireKind.Data, Payload = frame.Payload, Offset = BinaryPrimitives.ReadUInt64BigEndian(frame.Payload) };
        }
        catch (SuperDropFrameException) { return new WireItem { Kind = WireKind.Malformed }; }
        catch (EndOfStreamException) { return new WireItem { Kind = WireKind.Closed }; }
        catch (Exception e) when (e is SuperDropTlsException or IOException or ObjectDisposedException or System.Net.Sockets.SocketException) { return new WireItem { Kind = WireKind.Broken }; }
    }

    public static ValueTask SendAsync(SuperDropTlsLine line, SuperDropMessage message, CancellationToken cancel = default) =>
        line.WriteFrameAsync(SuperDropRawFrame.Control, SuperDropMessages.Encode(message), cancel);

    public static bool IsLineError(Exception e) => e is SuperDropTlsException or IOException or ObjectDisposedException or System.Net.Sockets.SocketException;
}

/// <summary>Keeps Windows awake while transfers run (<c>SetThreadExecutionState</c> through a held reference count).</summary>
internal sealed class SuperDropKeepAwakeCounter : ISuperDropKeepAwake
{
    private readonly object _lock = new();
    private int _holds;

    public IDisposable Hold()
    {
        lock (_lock) { if (_holds++ == 0) Apply(true); }
        return new Release(this);
    }

    private void Drop() { lock (_lock) { if (--_holds == 0) Apply(false); } }

    private static void Apply(bool on)
    {
        // ES_CONTINUOUS | ES_SYSTEM_REQUIRED while a transfer runs; plain ES_CONTINUOUS lets go. The state belongs to the calling thread, so a dedicated thread would be needed to span calls.
        // A power request object would hold across threads; SetThreadExecutionState with ES_CONTINUOUS holds until the same thread says otherwise, so the work is done on one long-lived thread.
        Awake.Set(on);
    }

    private sealed class Release(SuperDropKeepAwakeCounter owner) : IDisposable
    {
        private int _done;
        public void Dispose() { if (Interlocked.Exchange(ref _done, 1) == 0) owner.Drop(); }
    }

    /// <summary>The state is per thread, so one thread does all the setting.</summary>
    private static class Awake
    {
        private static readonly System.Collections.Concurrent.BlockingCollection<bool> Queue = new();
        private static Thread? _thread;
        private static readonly object Gate = new();

        public static void Set(bool on)
        {
            lock (Gate)
            {
                _thread ??= new Thread(Run) { IsBackground = true, Name = "SuperDrop keep awake" };
                if (!_thread.IsAlive && _thread.ThreadState.HasFlag(ThreadState.Unstarted)) _thread.Start();
            }
            Queue.Add(on);
        }

        private static void Run()
        {
            foreach (var on in Queue.GetConsumingEnumerable())
                NativeAwake.SetThreadExecutionState(on ? 0x80000001u /* ES_CONTINUOUS | ES_SYSTEM_REQUIRED */ : 0x80000000u);
        }
    }

    private static class NativeAwake
    {
        [System.Runtime.InteropServices.DllImport("kernel32.dll")]
        public static extern uint SetThreadExecutionState(uint flags);
    }
}
