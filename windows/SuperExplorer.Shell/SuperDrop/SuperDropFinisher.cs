using System.Collections.Concurrent;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>How a worker finished one buffered file.</summary>
internal enum SuperDropFinishResult { Good, BadHash, DiskFailed, Skipped }

/// <summary>
/// The disk work of many small files done side by side (§15.7's receiving half): a file that fits in memory is kept until its <c>fileend</c> arrives, then a worker hashes it, makes it (one handle), keeps its
/// Mac data, puts the Mark of the Web and sets its dates, while the line goes on reading the next files. On a disk where creating a file costs about a millisecond (and a Zone.Identifier stream two more) this
/// is the difference between one core waiting and eight. What is in flight is bounded: at most <see cref="MaxFiles"/> files of at most <see cref="SuperDropFileSink.BufferedLimit"/> bytes (16 MiB).
/// The session still gets every answer in the order the files ended (it asks the machine for them one by one), so the conversation does not change.
/// </summary>
internal sealed class SuperDropFileFinisher : IDisposable
{
    public const int MaxFiles = 64;

    private sealed record Job(SuperDropFileSink Sink, string Expected, TaskCompletionSource<SuperDropFinishResult> Done);

    private readonly BlockingCollection<Job> _jobs = new();
    private readonly SemaphoreSlim _room = new(MaxFiles, MaxFiles);
    private readonly Thread[] _workers;
    private volatile bool _stopping;

    public SuperDropFileFinisher(int workers)
    {
        _workers = new Thread[Math.Max(1, workers)];
        for (var i = 0; i < _workers.Length; i++)
        {
            _workers[i] = new Thread(Run) { IsBackground = true, Name = "SuperDrop finish " + i };
            _workers[i].Start();
        }
    }

    /// <summary>Hands a whole, buffered file to the workers; waits (without a thread) while 64 files are already in flight.</summary>
    public async ValueTask<Task<SuperDropFinishResult>> SubmitAsync(SuperDropFileSink sink, string expectedSha256, CancellationToken cancel)
    {
        await _room.WaitAsync(cancel).ConfigureAwait(false);
        var done = new TaskCompletionSource<SuperDropFinishResult>(TaskCreationOptions.RunContinuationsAsynchronously);
        if (_stopping || !_jobs.TryAdd(new Job(sink, expectedSha256, done))) { sink.Dispose(); _room.Release(); done.SetResult(SuperDropFinishResult.Skipped); }
        return done.Task;
    }

    private void Run()
    {
        foreach (var job in _jobs.GetConsumingEnumerable())
        {
            try
            {
                job.Done.SetResult(_stopping ? SuperDropFinishResult.Skipped : job.Sink.CompleteBuffered(job.Expected) ? SuperDropFinishResult.Good : SuperDropFinishResult.BadHash);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or SuperDropWriteException) { job.Sink.Log?.Invoke("finish: " + e.GetType().Name + " " + e.Message); job.Done.SetResult(SuperDropFinishResult.DiskFailed); }
            catch (Exception e) { job.Done.SetException(e); }
            finally { job.Sink.Dispose(); _room.Release(); }
        }
    }

    /// <summary>No new work is started; what is in flight ends (skipped), and every worker has returned when this does. Call it before the working folder is removed.</summary>
    public void Stop()
    {
        _stopping = true;
        _jobs.CompleteAdding();
        foreach (var worker in _workers) if (worker != Thread.CurrentThread) worker.Join();
    }

    public void Dispose() => Stop();
}
