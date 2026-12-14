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

    public void Dispose() => file.Dispose();
}
