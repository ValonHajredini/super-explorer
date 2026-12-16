using System.Diagnostics;

namespace SuperExplorer.Core;

/// <summary>Tells when something inside a folder changes. The Windows one is SuperExplorer.Shell's <c>FolderWatcher</c>.</summary>
public interface IFolderWatcher
{
    /// <summary>
    /// Watches the direct content of <paramref name="folder"/> until the result is disposed. <paramref name="changed"/> is called on
    /// any thread; its argument is true when this watch has stopped working (the folder went, the network dropped). Changes that
    /// were too many to report arrive as one ordinary call. Null when the folder cannot be watched. May block: not for the UI thread.
    /// </summary>
    IDisposable? Watch(string folder, Action<bool> changed);
}

/// <summary>
/// One listing per folder, shared by everything that shows it, as the Mac's <c>DirectoryStore</c>. While someone is subscribed the
/// folder is watched (one watch however many subscribers) and listed again when it changes. A folder asked for again shows what it
/// held last time at once (<see cref="Subscription.Cached"/>) and is listed again behind that (stale-while-revalidate); the
/// <c>capacity</c> most recently left folders are remembered.
/// </summary>
public sealed class DirectoryStore(IDirectoryLister lister, IFolderWatcher? watcher = null, int capacity = 40)
{
    /// <summary>Changes are gathered this long before the folder is listed again; a slow folder gathers as long as it takes to list.</summary>
    private static readonly TimeSpan Settle = TimeSpan.FromMilliseconds(100), LongestSettle = TimeSpan.FromSeconds(2);

    private readonly object gate = new();
    private readonly Dictionary<string, Folder> folders = new(PathUtil.Comparer);
    private long clock;
    private Task closing = Task.CompletedTask;

    /// <summary>Done when the watches that have been let go are closed (before a drive is ejected).</summary>
    public Task WhenClosedAsync()
    {
        lock (gate) return closing;
    }

    private sealed class Folder(string path)
    {
        public readonly string Path = path;
        public readonly List<Subscription> Subscribers = [];
        public DirectoryListing? Cached;
        public IDisposable? Watch;
        public TaskCompletionSource? Waiters;
        public CancellationTokenSource? Cancel;
        public TimeSpan Took;
        public bool Running, Dirty, Scheduled;
        public int Held;
        public long Left;
    }

    /// <summary>How many folders are being watched now.</summary>
    public int WatchedCount
    {
        get { lock (gate) return folders.Values.Count(f => f.Watch != null); }
    }

    /// <summary>
    /// Stops watching every followed folder that is, or lies inside, one of <paramref name="paths"/>, at once: a watch holds a
    /// handle that would block renaming, moving or deleting a folder above it. Disposing the result watches again and lists anew.
    /// </summary>
    public IDisposable ReleaseWatches(IReadOnlyCollection<string> paths)
    {
        var held = new List<Folder>();
        var watches = new List<IDisposable>();
        lock (gate)
        {
            foreach (var folder in folders.Values)
            {
                if (!paths.Any(p => PathUtil.Same(folder.Path, p) || PathUtil.IsInside(folder.Path, p))) continue;
                folder.Held++;
                held.Add(folder);
                if (folder.Watch is { } watch) watches.Add(watch);
                folder.Watch = null;
            }
        }
        foreach (var watch in watches) watch.Dispose();
        return new Resume(this, held);
    }

    private sealed class Resume(DirectoryStore store, List<Folder> held) : IDisposable
    {
        private bool done;

        public void Dispose()
        {
            if (done) return;
            done = true;
            foreach (var folder in held)
            {
                lock (store.gate) folder.Held--;
                _ = store.RefreshAsync(folder);
            }
        }
    }

    /// <summary>
    /// Follows <paramref name="path"/>. <paramref name="deliver"/> gets every listing made from now on that differs from the last
    /// one it got (the first one always), on the synchronisation context this is called on. Nothing is listed until
    /// <see cref="Subscription.RefreshAsync"/>.
    /// </summary>
    public Subscription Subscribe(string path, Func<DirectoryListing, Task> deliver)
    {
        lock (gate)
        {
            var key = PathUtil.Normalize(path);
            if (!folders.TryGetValue(key, out var folder)) folders[key] = folder = new Folder(key);
            var subscription = new Subscription(this, folder, folder.Cached, deliver, SynchronizationContext.Current);
            folder.Subscribers.Add(subscription);
            return subscription;
        }
    }

    public sealed class Subscription : IDisposable
    {
        private readonly DirectoryStore store;
        private readonly object folder;
        private readonly Func<DirectoryListing, Task> deliver;
        private readonly SynchronizationContext? context;
        private DirectoryListing? last;
        private volatile bool disposed;

        internal Subscription(
            DirectoryStore store, object folder, DirectoryListing? cached, Func<DirectoryListing, Task> deliver, SynchronizationContext? context)
        {
            this.store = store;
            this.folder = folder;
            this.deliver = deliver;
            this.context = context;
            Cached = cached;
        }

        /// <summary>What the folder held when last listed, possibly out of date; null when it is not remembered.</summary>
        public DirectoryListing? Cached { get; }

        /// <summary>Lists the folder (again); done when a listing made after this call has been delivered.</summary>
        public Task RefreshAsync() => disposed ? Task.CompletedTask : store.RefreshAsync((Folder)folder);

        internal Task DeliverAsync(DirectoryListing listing)
        {
            if (disposed || (last != null && last.ErrorCode == listing.ErrorCode && last.Entries.SequenceEqual(listing.Entries)))
                return Task.CompletedTask;
            last = listing;
            if (context == null) return deliver(listing);
            var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            context.Post(async _ =>
            {
                try
                {
                    if (!disposed) await deliver(listing);
                    done.SetResult();
                }
                catch (Exception error) { done.SetException(error); }
            }, null);
            return done.Task;
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            store.Release((Folder)folder, this);
        }
    }

    private Task RefreshAsync(Folder folder)
    {
        lock (gate)
        {
            if (folder.Subscribers.Count == 0) return Task.CompletedTask;
            folder.Dirty = true;
            folder.Waiters ??= new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            var waiting = folder.Waiters.Task;
            if (!folder.Running)
            {
                folder.Running = true;
                _ = Task.Run(() => RunAsync(folder));
            }
            return waiting;
        }
    }

    /// <summary>The one loop that lists a folder: never two listings of it at once, and one more after a change that came meanwhile.</summary>
    private async Task RunAsync(Folder folder)
    {
        while (true)
        {
            TaskCompletionSource? waiters;
            CancellationToken cancel;
            bool watch;
            lock (gate)
            {
                if (!folder.Dirty || folder.Subscribers.Count == 0)
                {
                    folder.Running = false;
                    return;
                }
                folder.Dirty = false;
                waiters = folder.Waiters;
                folder.Waiters = null;
                folder.Cancel = new CancellationTokenSource();
                cancel = folder.Cancel.Token;
                watch = folder.Watch == null && folder.Held == 0;
            }
            try
            {
                // watching starts before the listing, so nothing that happens in between is missed
                if (watch) StartWatching(folder);
                var took = Stopwatch.StartNew();
                DirectoryListing listing;
                try { listing = await lister.ListAsync(folder.Path, cancel); }
                catch (OperationCanceledException)
                {
                    waiters?.TrySetResult();
                    continue;
                }
                catch (Exception error) // a lister answers with an error code; anything else must still not end the app
                {
                    listing = new DirectoryListing(folder.Path, [], -1, error.Message);
                }
                Subscription[] subscribers;
                lock (gate)
                {
                    folder.Took = took.Elapsed;
                    folder.Cached = listing.Failed ? null : listing;
                    subscribers = folder.Subscribers.ToArray();
                }
                // a folder that cannot be read is not held open
                if (listing.Failed) StopWatching(folder);
                await Task.WhenAll(subscribers.Select(s => s.DeliverAsync(listing)));
                waiters?.TrySetResult();
            }
            catch (Exception error) { waiters?.TrySetException(error); }
        }
    }

    private void StartWatching(Folder folder)
    {
        if (watcher == null) return;
        var made = watcher.Watch(folder.Path, lost => OnChanged(folder, lost));
        lock (gate)
        {
            if (folder.Subscribers.Count > 0 && folder.Watch == null && folder.Held == 0)
            {
                folder.Watch = made;
                return;
            }
        }
        made?.Dispose();
    }

    private void StopWatching(Folder folder)
    {
        IDisposable? watch;
        lock (gate)
        {
            watch = folder.Watch;
            folder.Watch = null;
        }
        watch?.Dispose();
    }

    private void OnChanged(Folder folder, bool lost)
    {
        // closed before the folder is listed again: an open handle would keep a deleted folder half there
        if (lost) StopWatching(folder);
        TimeSpan wait;
        lock (gate)
        {
            if (folder.Scheduled || folder.Subscribers.Count == 0) return;
            folder.Scheduled = true;
            wait = folder.Took < Settle ? Settle : folder.Took > LongestSettle ? LongestSettle : folder.Took;
        }
        _ = Task.Delay(wait).ContinueWith(_ =>
        {
            lock (gate) folder.Scheduled = false;
            return RefreshAsync(folder);
        }, TaskScheduler.Default);
    }

    private void Release(Folder folder, Subscription subscription)
    {
        IDisposable? watch;
        TaskCompletionSource? waiters;
        lock (gate)
        {
            folder.Subscribers.Remove(subscription);
            if (folder.Subscribers.Count > 0) return;
            folder.Cancel?.Cancel();
            folder.Dirty = false;
            waiters = folder.Waiters;
            folder.Waiters = null;
            watch = folder.Watch;
            folder.Watch = null;
            folder.Left = ++clock;
            var idle = folders.Values.Where(f => f.Subscribers.Count == 0).OrderByDescending(f => f.Left).ToList();
            foreach (var old in idle.Skip(capacity)) folders.Remove(old.Path);
        }
        waiters?.TrySetResult();
        // closing a handle on a share that went away can block
        if (watch != null)
        {
            var closed = Task.Run(watch.Dispose);
            lock (gate) closing = Task.WhenAll(closing, closed);
        }
    }
}
