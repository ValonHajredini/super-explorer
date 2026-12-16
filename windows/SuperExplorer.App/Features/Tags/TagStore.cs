using Microsoft.UI.Dispatching;
using SuperExplorer.App.Features.Undo;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Tags;

/// <summary>
/// The app's one view of the tags (w_40). UI thread; the streams are read and written off it, one batch at a time. A file's tags are read
/// only when something asks to draw them (<see cref="Look"/>), kept in a cache, and corrected when a write of ours or a journal entry
/// (copy, move, trash) says so. The index of "which files wear which tag" (<c>settings\tags.json</c>) is learned as files are read and
/// written; it is only a lead for the "Files tagged X" list, which checks every file again.
/// </summary>
internal sealed class TagStore
{
    private static TagStore? shared;
    public static TagStore For(AppServices services) => shared ??= new TagStore(services);

    private const int ReadBatch = 400, CacheLimit = 40_000;

    private readonly AppServices services;
    private readonly string path;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private readonly object diskGate = new();
    private readonly Dictionary<string, IReadOnlyList<FileTag>> cache = new(PathUtil.Comparer);
    private readonly HashSet<string> wanted = new(PathUtil.Comparer);
    /// <summary>Files a copy or move just made: whatever was read about them before is out of date, even a read still on its way.</summary>
    private readonly HashSet<string> relearn = new(PathUtil.Comparer);
    private string refusedPrefix = "";
    private bool pumping, saveQueued;
    private int generation;

    private TagStore(AppServices services)
    {
        this.services = services;
        path = SettingsText.PathFor(services.Environment.UserData, "tags");
        (Index, Colors) = TagIndex.FromJson(SettingsText.Read(path));
        Files = new TagFiles { SupportOverride = p => refusedPrefix.Length > 0 && p.StartsWith(refusedPrefix, StringComparison.OrdinalIgnoreCase) ? false : null };
        services.FollowMoves.Register("tags", onMoves: (moves, _) => Followed(moves), onTrashed: (gone, _) => Forgotten(gone));
        services.Journal.Recorded += OnJournal;
    }

    public ITagFiles Files { get; }
    public TagIndex Index { get; private set; }
    public TagColorBook Colors { get; private set; }

    /// <summary>Paths whose tags are now known to be different (or newly known to have tags): the views redraw those rows.</summary>
    public event Action<IReadOnlyCollection<string>>? Changed;
    /// <summary>Something in the set of tags in use changed (the sidebar's rows).</summary>
    public event Action? InUseChanged;

    public int Generation => generation;
    public int Reads { get; private set; }
    public int Batches { get; private set; }
    public int Writes { get; private set; }
    public int Rereads { get; private set; }
    public int UndoRestores { get; private set; }
    public List<string> Told { get; } = [];
    /// <summary>The last reads that came back with something, and the copies and moves told of (tests).</summary>
    public List<string> Trace { get; } = [];
    private void Note(string text)
    {
        Trace.Add(text);
        if (Trace.Count > 60) Trace.RemoveAt(0);
    }
    public List<TagFailure> Failures { get; } = [];

    /// <summary>Test seam: every path under this prefix behaves as on a drive that keeps no streams (an exFAT stick). Empty = none.</summary>
    public void RefuseDrive(string prefix)
    {
        refusedPrefix = prefix;
        cache.Clear();
        generation++;
    }

    // MARK: asking

    private static string Key(string path) => PathUtil.Normalize(path);

    /// <summary>The tags the file wears, colours resolved; null while they are not known yet (a read is on its way, and <see cref="Changed"/> follows).</summary>
    public IReadOnlyList<FileTag>? Look(string path)
    {
        var key = Key(path);
        if (cache.TryGetValue(key, out var tags)) return tags;
        if (wanted.Add(key) && !pumping) Pump();
        return null;
    }

    /// <summary>The tags this instant, for a menu: reads what is not known, at once (a selection is small; at most 1,000 files).</summary>
    public IReadOnlyList<IReadOnlyList<FileTag>?> LookNow(IReadOnlyList<string> paths)
    {
        var result = new List<IReadOnlyList<FileTag>?>(paths.Count);
        var budget = 1000;
        foreach (var p in paths)
        {
            if (result.Count >= 2000) { result.Add(null); continue; } // a huge selection: nobody reads (or normalises) the rest
            var key = Key(p);
            if (cache.TryGetValue(key, out var tags)) result.Add(tags);
            else if (budget-- > 0)
            {
                var read = Resolve(Files.Read(key));
                Integrate(key, read, quiet: true);
                result.Add(read);
            }
            else result.Add(null);
        }
        return result;
    }

    private IReadOnlyList<FileTag> Resolve(TagRead read) =>
        read.IsOk ? read.Tags.Select(Colors.Resolve).ToList() : [];

    // timers are fields: one nobody holds can be collected before it ticks
    private DispatcherQueueTimer? pumpTimer, saveTimer;

    private void Pump()
    {
        pumping = true;
        // a moment to collect what a screenful of rows asks for
        pumpTimer ??= MakeTimer(15, () => _ = ReadWantedAsync());
        pumpTimer.Start();
    }

    private DispatcherQueueTimer MakeTimer(int milliseconds, Action tick)
    {
        var timer = queue.CreateTimer();
        timer.Interval = TimeSpan.FromMilliseconds(milliseconds);
        timer.IsRepeating = false;
        timer.Tick += (_, _) => tick();
        return timer;
    }

    private async Task ReadWantedAsync()
    {
        try
        {
            while (wanted.Count > 0)
            {
                var batch = wanted.Take(ReadBatch).ToList();
                foreach (var p in batch) wanted.Remove(p);
                var again = batch.Where(relearn.Contains).ToList();
                foreach (var p in again) relearn.Remove(p);
                batch.RemoveAll(p => cache.ContainsKey(p) && !again.Contains(p, PathUtil.Comparer));
                if (batch.Count == 0) continue;
                Batches++;
                var reads = await Task.Run(() => batch.Select(p => (p, read: Files.Read(p))).ToList());
                Reads += reads.Count;
                var changed = new List<string>();
                foreach (var (p, read) in reads)
                {
                    if (read.Status == TagReadStatus.Missing) continue; // not there (yet): asked again when a row next draws it
                    Note($"read {PathUtil.Name(p)} {read.Status} {read.Tags.Count} relearn={relearn.Contains(p)}");
                    if (relearn.Contains(p)) continue; // a copy or a move was told of meanwhile: this answer is old, the next is on its way
                    var tags = Resolve(read);
                    Integrate(p, tags, quiet: true);
                    if (tags.Count > 0) changed.Add(p);
                }
                if (changed.Count > 0) RaiseChanged(changed);
            }
        }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            services.Log.Write("tags read failed: " + error);
        }
        finally { pumping = false; }
    }

    /// <summary>Puts what a read or a write found into the cache, the colour book and the index.</summary>
    private void Integrate(string key, IReadOnlyList<FileTag> tags, bool quiet)
    {
        if (cache.Count > CacheLimit) cache.Clear();
        cache[key] = tags;
        var learned = tags.Count > 0 && Colors.Learn(tags);
        var before = Index.InUse().Count;
        var indexed = Index.Set(key, tags);
        if (learned || indexed) QueueSave();
        if (indexed && (before != Index.InUse().Count || tags.Count > 0)) InUseChanged?.Invoke();
        if (!quiet) RaiseChanged([key]);
    }

    private void RaiseChanged(IReadOnlyCollection<string> paths)
    {
        generation++;
        Changed?.Invoke(paths);
    }

    private void QueueSave()
    {
        if (saveQueued) return;
        saveQueued = true;
        saveTimer ??= MakeTimer(400, () =>
        {
            saveQueued = false;
            SettingsText.Write(path, Index.ToJson(Colors));
        });
        saveTimer.Start();
    }

    /// <summary>Writes the index now (the app is closing, or a test looks at the file).</summary>
    public void Flush() => SettingsText.Write(path, Index.ToJson(Colors));

    // MARK: writing

    /// <summary>
    /// Applies an edit to every path, off the UI thread. A file that cannot be written is told in words (<paramref name="window"/>); the others
    /// are done; what was done is one step of Edit ▸ Undo.
    /// </summary>
    public async Task<TagApplyResult> ApplyAsync(WindowContext? window, TagEditOp op, IReadOnlyList<string> paths)
    {
        var keys = paths.Select(Key).Distinct(PathUtil.Comparer).ToList();
        var result = await Task.Run(() =>
        {
            lock (diskGate) return TagWriter.Apply(Files, op, keys, Colors.ColorOf);
        });
        Writes += result.Changes.Count;
        var changed = new List<string>();
        foreach (var change in result.Changes)
        {
            Integrate(change.Path, change.After.Select(Colors.Resolve).ToList(), quiet: true);
            changed.Add(change.Path);
        }
        foreach (var path in result.Unchanged.Where(p => !cache.ContainsKey(p))) wanted.Add(path);
        if (changed.Count > 0) RaiseChanged(changed);
        if (result.Changes.Count > 0) Register(op, result.Changes);
        if (result.Failures.Count > 0) await TellAsync(window, result.Failures);
        return result;
    }

    private async Task TellAsync(WindowContext? window, IReadOnlyList<TagFailure> failures)
    {
        Failures.AddRange(failures);
        var (title, detail) = TagWording.Message(failures);
        Told.Add(title + " " + detail);
        if (window != null) await window.TellAsync(title, detail);
        else services.Log.Write($"told: {title} {detail}");
    }

    // MARK: undo

    private void Register(TagEditOp op, IReadOnlyList<TagChange> changes)
    {
        var step = new UndoStep
        {
            Op = JournalOp.Tags, Kind = UndoKind.Move, Items = [],
            Foreign = new ForeignUndo(op.Wording, direction => Restore(changes, direction)),
        };
        UndoCenter.For(services).History.Register(step);
    }

    /// <summary>Runs off the UI thread (inside the undo): puts every file back, but only one that still holds what the edit left.</summary>
    private UndoOutcome Restore(IReadOnlyList<TagChange> changes, UndoDirection direction)
    {
        var undo = direction == UndoDirection.Undo;
        var done = new List<UndoItem>();
        var failures = new List<UndoFailure>();
        var restored = new List<TagChange>();
        lock (diskGate)
        {
            foreach (var change in changes)
            {
                var status = TagWriter.Restore(Files, change, undo, out var failure);
                switch (status)
                {
                    case TagRestoreStatus.Done:
                        done.Add(new UndoItem { Done = new UndoPlace(null), Undone = new UndoPlace(null) });
                        restored.Add(change);
                        break;
                    case TagRestoreStatus.ChangedSince:
                        failures.Add(new UndoFailure(change.Path, UndoFailureReason.ChangedSince,
                            $"The tags of “{PathUtil.Name(change.Path)}” were changed since, so they were left alone."));
                        break;
                    default:
                        failures.Add(new UndoFailure(change.Path, UndoFailureReason.Failed,
                            failure != null ? TagWording.Message([failure]).Detail : ""));
                        break;
                }
            }
        }
        queue.TryEnqueue(() =>
        {
            UndoRestores++;
            foreach (var change in restored)
                Integrate(change.Path, (undo ? change.Before : change.After).Select(Colors.Resolve).ToList(), quiet: true);
            if (restored.Count > 0) RaiseChanged(restored.Select(c => c.Path).ToList());
        });
        return new UndoOutcome(done, failures, []);
    }

    // MARK: following the app's own file operations

    private void Followed(IReadOnlyList<PathMove> moves)
    {
        // the stream travelled with the file (on the same NTFS drive): what is known about it moves to the new name
        var carried = cache.Keys.Select(k => (From: k, To: Key(PathRebase.Rebase(k, moves)))).Where(m => !PathUtil.Same(m.From, m.To)).ToList();
        foreach (var (from, to) in carried)
        {
            var tags = cache[from];
            cache.Remove(from);
            cache[to] = tags;
        }
        if (Index.Rebase(moves)) QueueSave();
        if (carried.Count > 0) RaiseChanged(carried.Select(m => m.To).ToList());
        // a move to another drive is a copy and a delete: the stream may be gone, so the arrivals are read again
        foreach (var move in moves.Take(200).Where(m => !string.Equals(PathUtil.RootOf(m.From), PathUtil.RootOf(m.To), StringComparison.OrdinalIgnoreCase)))
            Learn([move.To]);
    }

    private void Forgotten(IReadOnlyList<string> gone)
    {
        var changed = false;
        foreach (var folder in gone)
        {
            var key = Key(folder);
            foreach (var k in cache.Keys.Where(k => PathUtil.Same(k, key) || PathUtil.IsInside(k, key)).ToList()) cache.Remove(k);
            changed |= Index.ForgetUnder(key);
        }
        if (changed)
        {
            QueueSave();
            InUseChanged?.Invoke();
        }
    }

    private void OnJournal(JournalEntry entry)
    {
        if (entry.Op is not (JournalOp.Copy or JournalOp.Duplicate)) return;
        var targets = entry.Items.Select(i => i.To).OfType<string>().Take(500).ToList();
        if (targets.Count == 0) return;
        if (queue.HasThreadAccess) Learn(targets);
        else queue.TryEnqueue(() => Learn(targets));
    }

    /// <summary>Reads these files (a copy keeps the stream on NTFS) and teaches the index and the rows what they wear.</summary>
    public void Learn(IEnumerable<string> paths)
    {
        foreach (var p in paths)
        {
            Note("learn " + PathUtil.Name(p));
            var key = Key(p);
            cache.Remove(key);
            relearn.Add(key);
            wanted.Add(key);
        }
        if (wanted.Count > 0 && !pumping) Pump();
    }

    // MARK: lists

    /// <summary>The paths the index leads to for a tag, each checked against the file's own stream; files that lost the tag leave the index.</summary>
    public async Task<IReadOnlyList<string>> FilesTaggedAsync(string name, CancellationToken cancel)
    {
        var lead = Index.Paths(name);
        var checkedPaths = await Task.Run(() => lead.Select(p =>
        {
            cancel.ThrowIfCancellationRequested();
            return (p, read: Files.Read(p));
        }).ToList(), cancel);
        Rereads += checkedPaths.Count;
        var kept = new List<string>();
        foreach (var (p, read) in checkedPaths)
        {
            if (read.Status == TagReadStatus.Missing)
            {
                cache.Remove(p);
                Index.Forget(p);
                continue;
            }
            if (!read.IsOk) continue;
            var tags = Resolve(read);
            if (TagEdit.Contains(name, tags)) kept.Add(p);
            Integrate(p, tags, quiet: true);
        }
        QueueSave();
        InUseChanged?.Invoke();
        return kept;
    }

    /// <summary>Test seam: forgets what is known about every file (cache and index), as a fresh start would.</summary>
    public void ForgetAll()
    {
        cache.Clear();
        Index = new TagIndex();
        generation++;
        InUseChanged?.Invoke();
        RaiseChanged([]);
    }
}
