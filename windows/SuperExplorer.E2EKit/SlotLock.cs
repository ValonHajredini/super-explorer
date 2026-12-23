namespace SuperExplorer.E2EKit;

/// <summary>
/// The limit on test apps running at once on the whole machine (4; <c>SE_E2E_SLOTS</c> 1–8 overrides): one locked file per slot in
/// the temp folder. Windows drops the lock with the process that held it, however that ends.
/// </summary>
public sealed class SlotLock : IDisposable
{
    private readonly FileStream file;
    public int Slot { get; }

    private SlotLock(FileStream file, int slot)
    {
        this.file = file;
        Slot = slot;
    }

    public static int SlotCount =>
        int.TryParse(Environment.GetEnvironmentVariable("SE_E2E_SLOTS"), out var n) && n is >= 1 and <= 8 ? n : 4;

    /// <summary>Waits for a free slot (45 minutes; <c>SE_E2E_SLOT_WAIT</c> seconds overrides).</summary>
    public static async Task<SlotLock> AcquireAsync(int? slots = null, TimeSpan? wait = null, string? folder = null)
    {
        var count = slots ?? SlotCount;
        var limit = wait ?? TimeSpan.FromSeconds(
            int.TryParse(Environment.GetEnvironmentVariable("SE_E2E_SLOT_WAIT"), out var s) && s > 0 ? s : 45 * 60);
        var clock = System.Diagnostics.Stopwatch.StartNew();
        while (true)
        {
            for (var slot = 0; slot < count; slot++)
            {
                try
                {
                    var path = Path.Combine(folder ?? Path.GetTempPath(), $"se-e2e-slot-{slot}.lock");
                    return new SlotLock(new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None), slot);
                }
                catch (IOException) { } // taken
                catch (UnauthorizedAccessException) { }
            }
            if (clock.Elapsed > limit) throw new E2EException($"No free test slot within {limit.TotalSeconds:0} s ({count} apps may run at once).");
            await Task.Delay(200);
        }
    }

    /// <summary>
    /// <paramref name="count"/> slots at once, or none: a test that runs several apps together takes all of them or waits holding
    /// nothing, so two such tests (or one of them and a single app) can never each hold part of what the other needs. When fewer than
    /// <paramref name="count"/> are free, whatever was taken is given back at once and the try is made again after a short random wait
    /// (so two waiting groups do not step in the same rhythm). More than the machine has is refused at once.
    /// </summary>
    public static async Task<IReadOnlyList<SlotLock>> AcquireManyAsync(int count, int? slots = null, TimeSpan? wait = null, string? folder = null)
    {
        var total = slots ?? SlotCount;
        if (count < 1) throw new ArgumentOutOfRangeException(nameof(count));
        if (count > total) throw new E2EException($"{count} apps cannot run together: the machine allows {total} at once (SE_E2E_SLOTS).");
        var limit = wait ?? TimeSpan.FromSeconds(
            int.TryParse(Environment.GetEnvironmentVariable("SE_E2E_SLOT_WAIT"), out var s) && s > 0 ? s : 45 * 60);
        var clock = System.Diagnostics.Stopwatch.StartNew();
        while (true)
        {
            var taken = new List<SlotLock>();
            for (var slot = 0; slot < total && taken.Count < count; slot++)
            {
                try
                {
                    var path = Path.Combine(folder ?? Path.GetTempPath(), $"se-e2e-slot-{slot}.lock");
                    taken.Add(new SlotLock(new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None), slot));
                }
                catch (IOException) { } // taken
                catch (UnauthorizedAccessException) { }
            }
            if (taken.Count == count) return taken;
            foreach (var part in taken) part.Dispose(); // never wait while holding a part
            if (clock.Elapsed > limit) throw new E2EException($"No {count} free test slots within {limit.TotalSeconds:0} s ({total} apps may run at once).");
            await Task.Delay(Random.Shared.Next(150, 450));
        }
    }

    public void Dispose() => file.Dispose();
}
