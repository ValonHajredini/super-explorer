namespace SuperExplorer.Core;

/// <summary>
/// Runs jobs on a few threads of its own, the NEWEST first (the Mac's <c>LIFOGate</c>): the tiles on screen asked after the ones
/// that have scrolled past, so they are served first, and a job cancelled while it waits simply leaves the queue. A job that is
/// running is not interrupted (a shell call cannot be); whoever asked drops its result.
/// </summary>
public sealed class LifoQueue : IDisposable
{
    private sealed class Job(Action run, Action cancel)
    {
        public readonly Action Run = run;
        public readonly Action Cancel = cancel;
    }

    private readonly object gate = new();
    private readonly LinkedList<Job> waiting = new(); // the newest last
    private readonly int workers;
    private readonly string name;
    private readonly Action<Thread>? configure;
    private int started, idle, running, peak;
    private bool closed;

    /// <param name="configure">Called on each thread before it starts (its apartment, for the shell).</param>
    public LifoQueue(int workers, string name, Action<Thread>? configure = null)
    {
        this.workers = Math.Max(1, workers);
        this.name = name;
        this.configure = configure;
    }

    public int RunningCount { get { lock (gate) return running; } }
    public int WaitingCount { get { lock (gate) return waiting.Count; } }
    /// <summary>The most jobs that ever ran at once.</summary>
    public int PeakRunning { get { lock (gate) return peak; } }

    public Task<T> Run<T>(Func<T> work, CancellationToken cancellation = default)
    {
        var done = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        if (cancellation.IsCancellationRequested)
        {
            done.SetCanceled(cancellation);
            return done.Task;
        }
        var job = new Job(
            () =>
            {
                try { done.TrySetResult(work()); }
                catch (Exception error) { done.TrySetException(error); }
            },
            () => done.TrySetCanceled(cancellation));
        LinkedListNode<Job> node;
        lock (gate)
        {
            ObjectDisposedException.ThrowIf(closed, this);
            node = waiting.AddLast(job);
            if (idle == 0 && started < workers) Start();
            Monitor.Pulse(gate);
        }
        if (cancellation.CanBeCanceled)
        {
            var registration = cancellation.Register(() =>
            {
                lock (gate)
                {
                    if (node.List == null) return; // already running
                    waiting.Remove(node);
                }
                job.Cancel();
            });
            _ = done.Task.ContinueWith(_ => registration.Dispose(), TaskScheduler.Default);
        }
        return done.Task;
    }

    private void Start()
    {
        started++;
        var thread = new Thread(Work) { IsBackground = true, Name = $"{name} {started}" };
        configure?.Invoke(thread);
        thread.Start();
    }

    private void Work()
    {
        while (true)
        {
            Job job;
            lock (gate)
            {
                while (waiting.Count == 0)
                {
                    if (closed) return;
                    idle++;
                    Monitor.Wait(gate);
                    idle--;
                }
                job = waiting.Last!.Value;
                waiting.RemoveLast();
                running++;
                peak = Math.Max(peak, running);
            }
            try { job.Run(); }
            finally { lock (gate) running--; }
        }
    }

    public void Dispose()
    {
        List<Job> left;
        lock (gate)
        {
            closed = true;
            left = waiting.ToList();
            waiting.Clear();
            Monitor.PulseAll(gate);
        }
        foreach (var job in left) job.Cancel();
    }
}
