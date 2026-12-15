namespace SuperExplorer.Core;

/// <summary>What a transfer has done at one moment. <see cref="BytesTotal"/> is null while Windows has not said.</summary>
public sealed record TransferSnapshot(
    long BytesDone = 0, long? BytesTotal = null, long ItemsDone = 0, long? ItemsTotal = null, string CurrentName = "",
    bool IsWaiting = false);

/// <summary>
/// What a running transfer has done so far, and how it is stopped. The thread that copies writes it, the UI reads
/// <see cref="Snapshot"/> a few times a second, and <see cref="Cancel"/> may come from anywhere. One transfer may run the engine
/// twice (a paste that also copies beside the originals): <see cref="BeginRun"/> keeps the counts adding up.
/// </summary>
public sealed class TransferTracker(int throttleMilliseconds = 0)
{
    /// <summary>The pause of <see cref="ThrottleMilliseconds"/> is per this many bytes.</summary>
    public const long ThrottleChunk = 256 * 1024;

    private readonly object gate = new();
    private readonly CancellationTokenSource cancel = new();
    private TransferSnapshot now = new();
    private long bytesBefore, itemsBefore;

    /// <summary>A pause after every <see cref="ThrottleChunk"/> written (<c>SE_COPY_THROTTLE_MS</c>, e2e only; 0 = none).</summary>
    public int ThrottleMilliseconds { get; } = Math.Max(0, throttleMilliseconds);

    public TransferSnapshot Snapshot
    {
        get { lock (gate) return now; }
    }

    /// <summary>
    /// The tests' seam: called on the thread that copies, after each report, so a test can cancel at a known point of the copy.
    /// </summary>
    public Action<TransferSnapshot>? Reported { get; init; }

    public bool IsCancelled => cancel.IsCancellationRequested;
    public CancellationToken Token => cancel.Token;

    /// <summary>Safe to call more than once and from any thread.</summary>
    public void Cancel() => cancel.Cancel();

    public void SetWaiting(bool waiting)
    {
        lock (gate) now = now with { IsWaiting = waiting };
    }

    /// <summary>A new run of the engine: its counts start at zero, ours go on.</summary>
    public void BeginRun()
    {
        lock (gate) (bytesBefore, itemsBefore) = (now.BytesDone, now.ItemsDone);
    }

    /// <summary>The engine's counts for the run under way. Answers the bytes written since the last report.</summary>
    public long Report(long bytesDone, long bytesTotal, long itemsDone, long itemsTotal)
    {
        long written;
        lock (gate)
        {
            written = Math.Max(0, bytesBefore + bytesDone - now.BytesDone);
            now = now with
            {
                BytesDone = now.BytesDone + written,
                BytesTotal = bytesTotal > 0 ? bytesBefore + bytesTotal : now.BytesTotal,
                ItemsDone = itemsBefore + itemsDone,
                ItemsTotal = itemsTotal > 0 ? itemsBefore + itemsTotal : now.ItemsTotal,
            };
        }
        Reported?.Invoke(Snapshot);
        return written;
    }

    public void SetCurrent(string name)
    {
        lock (gate) now = now with { CurrentName = name };
    }
}
