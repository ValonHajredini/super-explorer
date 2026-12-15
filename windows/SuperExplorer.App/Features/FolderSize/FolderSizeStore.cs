using System.Collections.Concurrent;
using System.Diagnostics;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Features.Volumes;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.FolderSize;

/// <summary>
/// The app's folder sizes (w_27): owns the <see cref="FolderSizeScheduler"/>, runs its walks off the UI thread (one
/// <see cref="FolderWalker"/> each), keeps the answers, watches the folders that are shown and follows the file journal. The UI
/// thread only does bookkeeping. Nobody calls "measure this": the windows say what they want (<see cref="FolderSizeDemand"/>).
/// <see cref="Bytes"/> is the thread-safe mirror a sort off the UI thread reads.
/// </summary>
internal sealed class FolderSizeStore
{
    private static FolderSizeStore? shared;
    public static FolderSizeStore For(AppServices services) => shared ??= new FolderSizeStore(services);

    private readonly AppServices services;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private readonly FolderSizeScheduler scheduler = new();
    private readonly Stopwatch clock = Stopwatch.StartNew();
    private readonly ConcurrentDictionary<string, long> published = new(PathUtil.Comparer);
    private readonly ConcurrentDictionary<string, long> soFar = new(PathUtil.Comparer);
    private readonly Dictionary<string, CancellationTokenSource> walks = new(PathUtil.Comparer);
    private readonly Dictionary<string, Task> walkTasks = new(PathUtil.Comparer);
    private readonly HashSet<string> requested = new(PathUtil.Comparer);
    private readonly Dictionary<string, List<string>> watchedBy = [];
    private readonly Dictionary<string, (int Refs, IDisposable? Watch)> roots = new(PathUtil.Comparer);
    private readonly HashSet<string> pendingChanges = new(PathUtil.Comparer);
    private readonly object changesLock = new();
    private DispatcherQueueTimer? wake, notify, flush;
    private TaskCompletionSource gate = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private bool holding, notifyPending, flushPending;
    private FolderSizeSettings settings;
    private int started, finished, cancelled, peak, waitingAtGate, inFlight, peakInFlight, batches, invalidations, journalFollowed;

    private FolderSizeStore(AppServices services)
    {
        this.services = services;
        settings = FolderSizeSettings.FromJson(SettingsText.Read(SettingsText.PathFor(services.Environment.UserData, "folder-size")));
        services.Journal.Recorded += entry => queue.TryEnqueue(() => Followed(entry));
    }

    /// <summary>The answers changed (coalesced to one call per 80 ms).</summary>
    public event Action? Changed;
    /// <summary>View ▸ Show folder sizes was switched.</summary>
    public event Action? ShowChanged;

    public bool ShowInList => settings.ShowInList;
    public int Version => scheduler.Version;
    private double Now => clock.Elapsed.TotalSeconds;

    public void SetShowInList(bool on)
    {
        if (settings.ShowInList == on) return;
        settings = settings with { ShowInList = on };
        SettingsText.Write(SettingsText.PathFor(services.Environment.UserData, "folder-size"), settings.ToJson());
        ShowChanged?.Invoke();
    }

    // MARK: reading

    /// <summary>The bytes of a measured folder; null when nobody has measured it. Safe from any thread.</summary>
    public long? Bytes(string folder) => published.TryGetValue(folder, out var bytes) ? bytes : null;

    public FolderSizeResult? Result(string folder) => scheduler.ResultOf(folder);

    /// <summary>What the walk of a folder has found so far (null when none runs).</summary>
    public long? SoFar(string folder) => soFar.TryGetValue(folder, out var bytes) ? bytes : null;

    public bool IsWanted(string folder) => scheduler.IsWanted(folder);

    public bool IsManualOnly(string folder) => FolderSizePolicy.IsManualOnly(folder, Mounts());

    public IReadOnlyList<string> Mounts() => VolumesStore.For(services).Volumes.Select(v => v.Path).ToList();

    /// <summary>The folders somebody asked to measure by hand (a drive's root: "Calculate").</summary>
    public IReadOnlyCollection<string> Requested => requested;

    public void Calculate(string folder)
    {
        if (!requested.Add(PathUtil.Normalize(folder))) return;
        ShowChanged?.Invoke(); // every window asks for it in its next demand
    }

    // MARK: demand (UI thread)

    public void SetSelected(string owner, IReadOnlyList<string> folders)
    {
        scheduler.SetSelected(owner, folders, Now);
        Pump();
    }

    public void SetPane(string owner, IReadOnlyList<string> visible, IReadOnlyList<string> listed, int focus)
    {
        scheduler.SetPane(owner, visible, listed, focus, Now);
        Pump();
    }

    public void RemoveOwner(string owner)
    {
        scheduler.RemoveOwner(owner, Now);
        SetWatched(owner, []);
        Pump();
    }

    /// <summary>The folders (recursively) that <paramref name="owner"/> wants to hear about. A drive's root is never watched.</summary>
    public void SetWatched(string owner, IReadOnlyList<string> folders)
    {
        var mounts = Mounts();
        var next = folders.Where(f => !FolderSizePolicy.IsManualOnly(f, mounts) && !VolumesStore.IsEjecting(f)).Distinct(PathUtil.Comparer).ToList();
        var old = watchedBy.GetValueOrDefault(owner) ?? [];
        if (old.SequenceEqual(next, PathUtil.Comparer)) return;
        if (next.Count == 0) watchedBy.Remove(owner);
        else watchedBy[owner] = next;
        foreach (var root in next.Except(old, PathUtil.Comparer))
        {
            var had = roots.TryGetValue(root, out var entry);
            roots[root] = had ? (entry.Refs + 1, entry.Watch) : (1, RecursiveFolderWatcher.Watch(root, FolderChanged));
        }
        var dropped = false;
        foreach (var root in old.Except(next, PathUtil.Comparer))
        {
            if (!roots.TryGetValue(root, out var entry)) continue;
            if (entry.Refs > 1)
            {
                roots[root] = (entry.Refs - 1, entry.Watch);
                continue;
            }
            entry.Watch?.Dispose();
            roots.Remove(root);
            // what lies below it is no longer watched (unless a watched folder covers it): shown from memory, walked again when wanted
            scheduler.Distrust(root, roots.Keys.ToList());
            dropped = true;
        }
        if (dropped) Pump();
    }

    private void FolderChanged(string folder)
    {
        lock (changesLock) pendingChanges.Add(folder);
        queue.TryEnqueue(() =>
        {
            if (flushPending) return;
            flushPending = true;
            flush ??= queue.CreateTimer();
            flush.IsRepeating = false;
            flush.Interval = TimeSpan.FromMilliseconds(400);
            flush.Tick -= OnFlush;
            flush.Tick += OnFlush;
            flush.Start();
        });
    }

    private void OnFlush(DispatcherQueueTimer timer, object args)
    {
        flushPending = false;
        string[] folders;
        lock (changesLock)
        {
            folders = [.. pendingChanges];
            pendingChanges.Clear();
        }
        if (folders.Length == 0) return;
        batches++;
        foreach (var folder in folders)
        {
            invalidations++;
            scheduler.Invalidate(folder, Now);
        }
        Pump();
    }

    /// <summary>An operation of the app moved, copied, created or removed something: what it touched is out of date at once.</summary>
    private void Followed(JournalEntry entry)
    {
        journalFollowed++;
        foreach (var item in entry.Items)
        {
            if (item.From != null)
            {
                if (entry.Op is JournalOp.Move or JournalOp.Rename or JournalOp.Recycle or JournalOp.Delete) Forget(item.From);
                scheduler.Invalidate(PathUtil.Parent(item.From), Now);
            }
            if (item.To != null) scheduler.Invalidate(PathUtil.Parent(item.To), Now);
        }
        Pump();
    }

    private void Forget(string folder)
    {
        scheduler.Forget(folder);
        foreach (var key in published.Keys)
            if (PathUtil.Comparer.Equals(key, folder) || PathUtil.IsInside(key, folder)) published.TryRemove(key, out _);
    }

    // MARK: running the plan

    private void Pump()
    {
        var plan = scheduler.Plan(Now);
        foreach (var folder in plan.Cancel)
            if (walks.Remove(folder, out var cts))
            {
                cancelled++;
                soFar.TryRemove(folder, out _);
                cts.Cancel();
            }
        foreach (var folder in plan.Start) Start(folder);
        peak = Math.Max(peak, scheduler.Running.Count);
        if (plan.WakeAt is { } at)
        {
            wake ??= queue.CreateTimer();
            wake.Stop();
            wake.IsRepeating = false;
            wake.Interval = TimeSpan.FromSeconds(Math.Max(0.01, at - Now));
            wake.Tick -= OnWake;
            wake.Tick += OnWake;
            wake.Start();
        }
    }

    private void OnWake(DispatcherQueueTimer timer, object args) => Pump();

    private void Start(string folder)
    {
        var cts = new CancellationTokenSource();
        walks[folder] = cts;
        started++;
        var token = cts.Token;
        var held = gate;
        var holdIt = holding;
        walkTasks[folder] = Task.Run(async () =>
        {
            var now = Interlocked.Increment(ref inFlight);
            InterlockedMax(ref peakInFlight, now);
            FolderTotals? totals = null;
            try
            {
                if (holdIt)
                {
                    Interlocked.Increment(ref waitingAtGate);
                    try { await held.Task.WaitAsync(token); }
                    finally { Interlocked.Decrement(ref waitingAtGate); }
                }
                // a drive that is being ejected is not opened (a walk holds directory handles)
                if (VolumesStore.IsEjecting(folder)) await Task.Delay(100);
                else totals = FolderWalker.Measure(folder, () => token.IsCancellationRequested, progress => soFar[folder] = progress.LogicalBytes);
            }
            catch (OperationCanceledException) { }
            catch (Exception error)
            {
                services.Log.Write($"folder size walk of {folder} failed: {error.Message}");
            }
            finally { Interlocked.Decrement(ref inFlight); }
            queue.TryEnqueue(() => Done(folder, cts, totals));
        });
    }

    /// <summary>
    /// A drive is being ejected: lets go of every recursive watch and ends every walk on it, and waits until the walks have
    /// closed their directory handles (a watch or a walk holds a handle that blocks renaming or ejecting a folder above it).
    /// </summary>
    public async Task ReleaseUnderAsync(string path)
    {
        bool Under(string p) => PathUtil.Same(p, path) || PathUtil.IsInside(p, path);
        foreach (var root in roots.Keys.Where(Under).ToList())
        {
            roots[root].Watch?.Dispose();
            roots[root] = (roots[root].Refs, null);
        }
        foreach (var folder in walks.Keys.Where(Under).ToList()) walks[folder].Cancel();
        var tasks = walkTasks.Where(t => Under(t.Key) && !t.Value.IsCompleted).Select(t => t.Value).ToList();
        if (tasks.Count > 0) await Task.WhenAny(Task.WhenAll(tasks), Task.Delay(5000));
    }

    private static void InterlockedMax(ref int target, int value)
    {
        int seen;
        while (value > (seen = Volatile.Read(ref target)))
            if (Interlocked.CompareExchange(ref target, value, seen) == seen) return;
    }

    private void Done(string folder, CancellationTokenSource cts, FolderTotals? totals)
    {
        // a walk the plan cancelled (and perhaps started again since) is not this one
        if (!walks.TryGetValue(folder, out var current) || !ReferenceEquals(current, cts)) return;
        walks.Remove(folder);
        walkTasks.Remove(folder);
        soFar.TryRemove(folder, out _);
        if (scheduler.Finished(folder, totals, Now) && totals is { } found)
        {
            finished++;
            published[folder] = found.LogicalBytes;
            Notify();
        }
        Pump();
    }

    private void Notify()
    {
        if (notifyPending) return;
        notifyPending = true;
        notify ??= queue.CreateTimer();
        notify.IsRepeating = false;
        notify.Interval = TimeSpan.FromMilliseconds(80);
        notify.Tick -= OnNotify;
        notify.Tick += OnNotify;
        notify.Start();
    }

    private void OnNotify(DispatcherQueueTimer timer, object args)
    {
        notifyPending = false;
        Changed?.Invoke();
    }

    // MARK: test seams

    /// <summary>Walks that start from now on wait at a gate until <see cref="Release"/> (e2e).</summary>
    public void Hold()
    {
        if (holding) return;
        holding = true;
        gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    public void Release()
    {
        holding = false;
        gate.TrySetResult();
    }

    public object Describe() => new
    {
        showInList = ShowInList,
        running = scheduler.Running.Keys.OrderBy(p => p, PathUtil.Comparer).ToList(),
        results = scheduler.Results.OrderBy(r => r.Key, PathUtil.Comparer).Take(300).ToDictionary(r => r.Key, r => new
        {
            bytes = r.Value.Bytes, allocated = r.Value.Totals.AllocatedBytes, items = r.Value.Totals.Items,
            unreadable = r.Value.Totals.UnreadableFolders, stale = r.Value.IsStale,
        }),
        walks = new { started, finished, cancelled, peak, inFlight, peakInFlight, waitingAtGate },
        held = holding,
        watch = new { roots = roots.Keys.OrderBy(p => p, PathUtil.Comparer).ToList(), batches, invalidations, journalFollowed },
        requested = requested.ToList(),
        version = scheduler.Version,
    };
}
