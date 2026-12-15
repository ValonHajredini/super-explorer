using Microsoft.UI.Dispatching;
using SuperExplorer.App.Features.DragDrop;
using SuperExplorer.App.Features.Transfers;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

using DropStackRules = SuperExplorer.Core.DropStack;

namespace SuperExplorer.App.Features.DropStack;

/// <summary>How the card shows one item.</summary>
internal sealed record StackItemState(DropStackCheck.Status Status, bool Vanishing, string? Reason);

/// <summary>What the status line under the card says; <see cref="Problem"/> draws it as a problem.</summary>
internal sealed record StackNotice(string Text, bool Problem);

/// <summary>
/// The app's one Drop Stack (<c>settings\dropstack.json</c>): the items, "keep the stack after moving", whether the list is open,
/// whether the card is switched off. Everything the stack does lives here — collecting, Move all / Copy all as transfers, what a
/// journal entry means for it, and looking at the items again (off the UI thread) — so every window's card shows the same.
/// UI thread; the disk is asked off it.
/// </summary>
internal sealed class DropStackStore
{
    private static DropStackStore? shared;
    public static DropStackStore For(AppServices services) => shared ??= new DropStackStore(services);

    private readonly AppServices services;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private readonly string path, cardPath;
    private readonly DropStackRules stack = new();
    private readonly Dictionary<string, StackItemState> states = [];
    private readonly Dictionary<string, DropStackFacts> facts = [];
    private readonly Dictionary<string, DateTime> lingering = [];
    private readonly Dictionary<string, string> failures = [];
    private readonly HashSet<WindowContext> attached = [];
    private readonly Task loading;
    private readonly TimeSpan linger;
    private DispatcherQueueTimer? timer;
    private DispatcherQueueTimer? graceTimer;
    private DropStackDrag? drag;
    private int ownRecords;
    private bool checking, again;

    private DropStackStore(AppServices services)
    {
        this.services = services;
        path = SettingsText.PathFor(services.Environment.UserData, "dropstack");
        cardPath = SettingsText.PathFor(services.Environment.UserData, "dropstack-card");
        linger = TimeSpan.FromMilliseconds(services.Environment.IsE2E
            && int.TryParse(System.Environment.GetEnvironmentVariable("SE_DROPSTACK_LINGER_MS"), out var ms) && ms >= 0 ? ms : 1800);
        loading = LoadAsync();
        // immediate: while the stack's own transfer records, it holds the follow-up back (ownRecords) — a turn later would be too late
        services.FollowMoves.Register("dropstack", onMoves: (_, entry) => OnJournal(entry), onTrashed: (_, entry) => OnJournal(entry),
            immediate: true);
    }

    public IReadOnlyList<string> Paths => stack.Paths;
    public bool Keep { get; private set; }
    public bool Expanded { get; private set; } = true;
    /// <summary>The card is switched off (View ▸ Drop Stack): no card, nothing collects. The collected items stay saved.</summary>
    public bool Hidden { get; private set; }
    /// <summary>A move or copy of the whole stack is under way.</summary>
    public bool Busy { get; private set; }
    public StackNotice? Notice { get; private set; }
    public int Saves { get; private set; }
    public int Checks { get; private set; }
    public int LeftOut { get; private set; }
    public object? LastAsk { get; private set; }
    public event Action? Changed;

    public Task LoadedAsync() => loading;

    private async Task LoadAsync()
    {
        var (file, card) = await Task.Run(() => (SettingsText.Read(path), SettingsText.Read(cardPath)));
        var saved = DropStackFile.FromJson(file);
        stack.Add(saved.Items);
        Keep = saved.KeepAfterMove;
        Expanded = saved.Expanded;
        Hidden = IsHiddenIn(card);
        Changed?.Invoke();
        _ = CheckAsync();
    }

    private static bool IsHiddenIn(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return false;
        try
        {
            using var document = System.Text.Json.JsonDocument.Parse(json);
            return document.RootElement.ValueKind == System.Text.Json.JsonValueKind.Object
                && document.RootElement.TryGetProperty("hidden", out var hidden) && hidden.ValueKind == System.Text.Json.JsonValueKind.True;
        }
        catch (System.Text.Json.JsonException) { return false; }
    }

    // MARK: windows that show the card

    public void Attach(WindowContext window)
    {
        attached.Add(window);
        window.WhenClosed(() => attached.Remove(window));
        EnsureTimer();
    }

    private void EnsureTimer()
    {
        if (timer == null)
        {
            timer = queue.CreateTimer();
            timer.Tick += (_, _) => _ = CheckAsync();
        }
        timer.Interval = TimeSpan.FromSeconds(stack.Count > 2000 ? 10 : 2);
        // looked at only while somebody can see the card, and there is something to look at
        if (attached.Count > 0 && !stack.IsEmpty && !Hidden) timer.Start();
        else timer.Stop();
    }

    // MARK: reading

    public string SourceName(string item) => DropStackRules.SourceFolderName(item);
    public bool IsDirectory(string item) => facts.TryGetValue(item, out var f) && f.IsDirectory;
    public StackItemState StateOf(string item) =>
        states.GetValueOrDefault(DropStackRules.Key(item), new StackItemState(DropStackCheck.Status.Present, false, null));
    public DropStackSummary Summary => new(stack.Paths, facts);

    /// <summary>The items a transfer or a drag may take: the ones that are there (not missing, not on an unplugged drive).</summary>
    public IReadOnlyList<string> Available =>
        stack.Paths.Where(p => StateOf(p) is { Status: DropStackCheck.Status.Present, Vanishing: false }).ToList();

    private void Touch(bool save = true)
    {
        if (save) Save();
        EnsureTimer();
        Changed?.Invoke();
    }

    // writes are small and rare: in place, in order (a quit right after still finds them)
    private void Save()
    {
        SettingsText.Write(path, new DropStackFile(stack.Paths.ToList(), Keep, Expanded).ToJson());
        Saves++;
    }

    // MARK: changing

    public async Task<int> AddAsync(IEnumerable<string> items)
    {
        await LoadedAsync();
        if (Hidden) return 0;
        var added = stack.Add(items);
        if (added.LeftOut > 0)
        {
            LeftOut += added.LeftOut;
            Notice = new StackNotice($"{Formatting.ItemCount(added.LeftOut)} didn’t fit: a Drop Stack holds {DropStackRules.MaxItems:N0} items.", true);
        }
        else if (added.Paths.Count > 0) Notice = null;
        if (added.Paths.Count > 0 || added.LeftOut > 0)
        {
            Touch();
            _ = CheckAsync();
        }
        return added.Paths.Count;
    }

    public async Task RemoveAsync(string item)
    {
        await LoadedAsync();
        if (!stack.Remove(item)) return;
        Forget(DropStackRules.Key(item));
        Notice = null;
        Touch();
    }

    public async Task ClearAsync()
    {
        await LoadedAsync();
        if (!stack.Clear()) return;
        states.Clear();
        facts.Clear();
        failures.Clear();
        lingering.Clear();
        Notice = null;
        Touch();
    }

    public void SetKeep(bool keep)
    {
        if (Keep == keep) return;
        Keep = keep;
        Touch();
    }

    public void SetExpanded(bool expanded)
    {
        if (Expanded == expanded) return;
        Expanded = expanded;
        Touch();
    }

    public void SetHidden(bool hidden)
    {
        if (Hidden == hidden) return;
        Hidden = hidden;
        SettingsText.Write(cardPath, $"{{ \"hidden\": {(hidden ? "true" : "false")} }}");
        Touch(save: false);
        if (!hidden) _ = CheckAsync();
    }

    private void Forget(string key)
    {
        states.Remove(key);
        facts.Remove(facts.Keys.FirstOrDefault(k => DropStackRules.Key(k) == key) ?? "");
        failures.Remove(key);
        lingering.Remove(key);
    }

    // MARK: what the journal says

    private bool MovingFiles => TransferCenter.For(services).All.Any(t => t.Kind == TransferKind.Move);

    private IReadOnlySet<int> RunningTransfers() => TransferCenter.For(services).All.Select(t => t.Id).ToHashSet();

    private void OnJournal(JournalEntry entry)
    {
        if (ownRecords > 0 || stack.IsEmpty) return; // the stack's own transfer: it applies its outcome itself
        var pairs = entry.Items.Where(i => i.From != null && i.To != null).Select(i => (i.From!, i.To!)).ToList();
        var froms = entry.Items.Select(i => i.From).OfType<string>().ToList();
        var changed = false;
        switch (entry.Op)
        {
            case JournalOp.Move or JournalOp.Rename:
                if (entry.Op == JournalOp.Move && !entry.IsReplay && drag != null)
                {
                    var verdict = drag.Judge(froms, DateTime.UtcNow, FileDrag.Started, drag.DropTransferRunning(RunningTransfers()));
                    if (verdict == DropStackDrag.Verdict.Expired) drag = null;
                    else if (verdict == DropStackDrag.Verdict.Ours && !Keep)
                    {
                        // the stack's own drag was dropped somewhere that moved the files: they are not collected any more
                        changed = stack.Forget(froms);
                        break;
                    }
                }
                changed = stack.Rebase(pairs);
                break;
            case JournalOp.Recycle or JournalOp.Delete:
                changed = stack.Forget(froms);
                break;
        }
        if (!changed) return;
        Touch();
        _ = CheckAsync();
    }

    // MARK: dragging the stack out

    /// <summary>The stack's drag began carrying these items.</summary>
    public void DragBegan(IReadOnlyList<string> carried)
    {
        FileDrag.Begin(carried);
        drag = new DropStackDrag(carried, FileDrag.Started, RunningTransfers());
    }

    /// <summary>The drag ended; <paramref name="moved"/> = its operation was a move.</summary>
    public void DragEnded(bool moved)
    {
        FileDrag.End();
        if (drag == null) return;
        if (!drag.Ended(moved, DateTime.UtcNow))
        {
            drag = null;
            return;
        }
        // the drop may be journaled a moment later (a big one when its transfer is over); after the grace only its own transfer counts
        graceTimer ??= queue.CreateTimer();
        graceTimer.Interval = TimeSpan.FromSeconds(DropStackDrag.GraceSeconds + 0.1);
        graceTimer.IsRepeating = false;
        graceTimer.Tick -= GraceOver;
        graceTimer.Tick += GraceOver;
        graceTimer.Start();
        // an external program moved the files (Explorer): nothing of ours says so, the look at the items will
        _ = CheckAsync();
    }

    private void GraceOver(DispatcherQueueTimer sender, object args)
    {
        if (drag == null) return;
        var running = RunningTransfers();
        drag.CloseGrace(running);
        if (!drag.DropTransferRunning(running)) drag = null;
    }

    public string? Dragging => drag == null ? null : $"{drag.Keys.Count} item(s), generation {drag.Generation}{(drag.EndedAt != null ? ", ended" : "")}";

    // MARK: looking at the items again

    /// <summary>Looks at every item off the UI thread: sizes, and whether it is gone (deleted) or only away (its drive is not there).</summary>
    public async Task CheckAsync()
    {
        if (checking)
        {
            again = true;
            return;
        }
        checking = true;
        try
        {
            do
            {
                again = false;
                await CheckOnceAsync();
            }
            while (again);
        }
        finally { checking = false; }
    }

    private async Task CheckOnceAsync()
    {
        await LoadedAsync();
        var items = stack.Paths.ToList();
        if (items.Count == 0 || Hidden) return;
        var volumes = services.Environment.VolumesDir;
        var found = await Task.Run(() => Look(items, volumes));
        Checks++;
        var now = DateTime.UtcNow;
        var doomed = new HashSet<string>();
        var changed = false;
        var schedule = false;
        foreach (var item in stack.Paths.ToList())
        {
            if (!found.TryGetValue(item, out var seen)) continue; // added while we looked: the next look
            var key = DropStackRules.Key(item);
            if (seen.Facts is { } known && !Equals(facts.GetValueOrDefault(item), known))
            {
                facts[item] = known;
                changed = true;
            }
            var next = seen.Status switch
            {
                DropStackCheck.Status.Offline => new StackItemState(DropStackCheck.Status.Offline, false, null),
                DropStackCheck.Status.Missing => Vanish(key, now, doomed, ref schedule),
                _ => new StackItemState(DropStackCheck.Status.Present, false, failures.GetValueOrDefault(key)),
            };
            if (seen.Status != DropStackCheck.Status.Missing) lingering.Remove(key);
            if (!Equals(states.GetValueOrDefault(key), next))
            {
                states[key] = next;
                changed = true;
            }
        }
        if (doomed.Count > 0)
        {
            var names = stack.Paths.Where(p => doomed.Contains(DropStackRules.Key(p))).Select(PathUtil.Name).ToList();
            stack.Remove(doomed);
            foreach (var key in doomed) Forget(key);
            Notice = new StackNotice(names.Count == 1
                ? $"“{names[0]}” is no longer there, so it left the Drop Stack."
                : $"{Formatting.ItemCount(names.Count)} are no longer there, so they left the Drop Stack.", false);
            Touch();
            return;
        }
        if (changed) Touch(save: false);
        if (schedule) _ = Task.Delay(linger + TimeSpan.FromMilliseconds(60)).ContinueWith(_ => queue.TryEnqueue(() => _ = CheckAsync()));
    }

    /// <summary>An item that is gone is shown "Missing — removing" for a moment first (an editor that saves by replacing the file does not lose it).</summary>
    private StackItemState Vanish(string key, DateTime now, HashSet<string> doomed, ref bool schedule)
    {
        if (!lingering.TryGetValue(key, out var deadline))
        {
            lingering[key] = now + linger;
            schedule = true;
        }
        else if (now >= deadline)
        {
            // never while the app itself is moving files: across drives the first items are gone from their place while the rest goes
            if (MovingFiles)
            {
                lingering[key] = now + linger;
                schedule = true;
            }
            else doomed.Add(key);
        }
        else schedule = true;
        return new StackItemState(DropStackCheck.Status.Missing, true, null);
    }

    private sealed record Seen(DropStackCheck.Status Status, DropStackFacts? Facts);

    private static Dictionary<string, Seen> Look(IReadOnlyList<string> items, string? volumesDir)
    {
        var answer = new Dictionary<string, Seen>();
        var mounted = new Dictionary<string, bool>(PathUtil.Comparer);
        foreach (var item in items)
        {
            var problem = DropStackCheck.Problem.None;
            DropStackFacts? known = null;
            try
            {
                var api = PathUtil.ForApi(item);
                var directory = File.GetAttributes(api).HasFlag(FileAttributes.Directory);
                known = new DropStackFacts(directory, directory ? null : new FileInfo(api).Length);
            }
            catch (Exception e) when (e is FileNotFoundException or DirectoryNotFoundException) { problem = DropStackCheck.Problem.NotFound; }
            // a drive that is not ready, a share that cannot be reached: the same as not there (the drive then tells which)
            catch (IOException e) when ((e.HResult & 0xFFFF) is 21 or 53 or 67) { problem = DropStackCheck.Problem.NotFound; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
            {
                problem = DropStackCheck.Problem.Other;
            }
            var isMounted = true;
            if (problem == DropStackCheck.Problem.NotFound && DropStackCheck.VolumeRoot(item, volumesDir) is { } root)
            {
                if (!mounted.TryGetValue(root, out isMounted))
                    mounted[root] = isMounted = SafeExists(root);
            }
            answer[item] = new Seen(DropStackCheck.StatusOf(problem, isMounted), known);
        }
        return answer;
    }

    private static bool SafeExists(string folder)
    {
        try { return Directory.Exists(PathUtil.ForApi(folder)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    // MARK: Move all to… / Copy all to…

    /// <summary>
    /// Asks for a folder, then moves or copies what is there as a transfer: progress and Cancel, turns with other transfers in the
    /// same folders, the journal, never an overwrite (a taken name gets "(2)"). The outcome is applied to the stack and saved in the
    /// transfer's own turn, so a quit that cancels it still leaves the stack right.
    /// </summary>
    public async Task RunAsync(WindowContext window, DropStackMode mode)
    {
        await LoadedAsync();
        if (Busy) return;
        var items = Available;
        if (items.Count == 0)
        {
            Notice = new StackNotice("Nothing in the Drop Stack can be reached right now.", true);
            Touch(save: false);
            return;
        }
        var destination = await AskFolderAsync(window, mode, items.Count);
        if (destination == null) return;
        var roots = DropStackOutcome.Roots(items);
        var move = mode == DropStackMode.Move;
        var center = TransferCenter.For(services);
        var transfer = center.Begin(move ? TransferKind.Move : TransferKind.Copy, roots, destination);
        Busy = true;
        Notice = new StackNotice($"{(move ? "Moving" : "Copying")} {Formatting.ItemCount(items.Count)} to “{PathUtil.Name(destination)}”…", false);
        Touch(save: false);
        DropStackOutcome? outcome = null;
        try
        {
            await center.RunAsync(transfer, async tracker =>
            {
                var owner = window.Host?.Handle ?? 0;
                var operations = FileOperations.Create(services.TestRecycleBin, services.Environment.Home, owner);
                PasteOutcome pasted;
                using (services.Directories.ReleaseWatches(move ? roots.ToList() : []))
                    pasted = await operations.PasteAsync(roots, destination, move, tracker, renameOnCollision: true);
                var done = pasted.Transferred.Done.Concat(pasted.Duplicated.Done).ToList();
                var failed = pasted.Transferred.Failures.Concat(pasted.Duplicated.Failures).ToList();
                // a move into the folder the item is in is left alone by the engine, and is no error
                var already = !move ? []
                    : roots.Where(r => PathUtil.Same(PathUtil.Parent(r), destination)
                        && !done.Any(d => PathUtil.Same(d.From, r)) && !failed.Any(f => PathUtil.Same(f.Path, r))).ToList();
                outcome = new DropStackOutcome(items, done, failed, already, pasted.Transferred.Cancelled || tracker.IsCancelled);
                // journal and apply in this turn: the transfers waiting for this one start only after it returns
                ownRecords++;
                try
                {
                    services.Journal.Record(move ? JournalOp.Move : JournalOp.Copy, pasted.Transferred.Done);
                    services.Journal.Record(JournalOp.Duplicate, pasted.Duplicated.Done);
                }
                finally { ownRecords--; }
                Apply(outcome, mode, destination);
            });
        }
        finally
        {
            Busy = false;
            Touch(save: false);
        }
        if (outcome != null) await ShowArrivalsAsync(window, destination, outcome.ArrivedPaths);
    }

    private void Apply(DropStackOutcome outcome, DropStackMode mode, string destination)
    {
        foreach (var (item, result) in outcome.Results)
        {
            var key = DropStackRules.Key(item);
            if (result is DropStackOutcome.Result.Failed failed) failures[key] = failed.Sentence;
            else failures.Remove(key);
        }
        stack.Replace(outcome.Updated(stack.Paths, mode, Keep));
        var keys = stack.Paths.Select(DropStackRules.Key).ToHashSet();
        foreach (var gone in states.Keys.Where(k => !keys.Contains(k)).ToList()) states.Remove(gone);
        Notice = new StackNotice(outcome.Message(mode, PathUtil.Name(destination)), outcome.FailedCount > 0);
        Save();
        EnsureTimer();
        Changed?.Invoke();
        _ = CheckAsync();
    }

    /// <summary>What arrived is selected in the panes of the window that show the folder.</summary>
    private static async Task ShowArrivalsAsync(WindowContext window, string folder, IReadOnlyList<string> arrived)
    {
        var here = arrived.Where(p => PathUtil.Same(PathUtil.Parent(p), folder)).ToList();
        foreach (var pane in window.Model.State.Tabs.SelectMany(t => t.Panes).Where(p => PathUtil.Same(p.Path, folder)).ToList())
        {
            await window.Model.ReloadAsync(pane.Id);
            if (here.Count > 0) window.Model.SetSelection(pane.Id, here);
        }
    }

    private async Task<string?> AskFolderAsync(WindowContext window, DropStackMode mode, int count)
    {
        string? picked;
        if (services.Environment.IsE2E)
        {
            // the answer is the file <user data>\e2e-dropstack-pick.json ({"path": …}), used up; none = cancelled
            var file = Path.Combine(services.Environment.UserData, "e2e-dropstack-pick.json");
            picked = null;
            try
            {
                if (File.Exists(file))
                {
                    using var document = System.Text.Json.JsonDocument.Parse(await File.ReadAllTextAsync(file));
                    picked = document.RootElement.TryGetProperty("path", out var p) ? p.GetString() : null;
                    File.Delete(file);
                }
            }
            catch (Exception e) when (e is IOException or System.Text.Json.JsonException or UnauthorizedAccessException) { picked = null; }
        }
        else
        {
            var picker = new Windows.Storage.Pickers.FolderPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.Desktop };
            picker.FileTypeFilter.Add("*");
            WinRT.Interop.InitializeWithWindow.Initialize(picker, window.Host?.Handle ?? 0);
            picked = (await picker.PickSingleFolderAsync())?.Path;
        }
        LastAsk = new { mode = mode.ToString().ToLowerInvariant(), count, picked };
        return picked is { Length: > 0 } ? PathUtil.Normalize(picked) : null;
    }
}
