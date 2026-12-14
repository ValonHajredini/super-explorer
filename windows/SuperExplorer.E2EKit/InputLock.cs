namespace SuperExplorer.E2EKit;

/// <summary>
/// The machine's one mouse and keyboard: the named mutex every test run takes before it sends real input, so parallel runs never
/// click into each other. A mutex belongs to a thread, so a thread of its own holds it while the test's tasks come and go.
/// </summary>
internal sealed class InputLock : IDisposable
{
    public const string Name = @"Local\SuperExplorerE2EInput";
    private static readonly TimeSpan Wait = TimeSpan.FromMinutes(5);
    private readonly ManualResetEventSlim release = new();
    private readonly Thread holder;

    private InputLock()
    {
        var taken = new TaskCompletionSource<bool>();
        holder = new Thread(() =>
        {
            using var mutex = new Mutex(false, Name);
            try
            {
                if (!mutex.WaitOne(Wait))
                {
                    taken.SetResult(false);
                    return;
                }
            }
            catch (AbandonedMutexException) { } // the last holder died: it is ours now
            taken.SetResult(true);
            release.Wait();
            mutex.ReleaseMutex();
        }) { IsBackground = true, Name = "se-e2e-input" };
        holder.Start();
        if (!taken.Task.Result) throw new E2EException($"Another test run held the input for more than {Wait.TotalMinutes:0} minutes.");
    }

    public static Task<InputLock> AcquireAsync() => Task.Run(() => new InputLock());

    public void Dispose()
    {
        release.Set();
        holder.Join();
        release.Dispose();
    }
}
