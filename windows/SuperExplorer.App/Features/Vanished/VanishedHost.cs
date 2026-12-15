using Microsoft.UI.Dispatching;
using SuperExplorer.App.Features.Transfers;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Vanished;

/// <summary>
/// Watches one window's panes for a folder that vanished under them: deleted, or renamed / moved by something other than Super
/// Explorer. The listing says "not found"; after a short settle the pane steps to where the folder went — a rename in place is
/// found by file identity and followed — or to the nearest folder above it that exists, the dead places dropped from its history,
/// and a small notice says so.
///
/// The settle keeps this and the app's own moves apart: a rename or move done here tells its panes in the same breath, so by the end
/// of the settle the pane is no longer on the dead path and is left alone. The one operation that takes longer than a breath is a
/// MOVE TO ANOTHER DISK (copy, delete the originals, then the journal): while a move transfer runs nothing steps away.
///
/// A watched folder that is renamed or deleted does not always make its own listing fail, so a light check (is it still a folder?
/// off the UI thread, twice a second) asks the pane to list again when it is not.
/// </summary>
public sealed class VanishedHost
{
    private static readonly TimeSpan Poll = TimeSpan.FromMilliseconds(500);

    private readonly WindowContext window;
    private readonly VanishedNotice notice = new();
    private readonly FileProbe probe = new();
    private readonly ReviveGate revive = new();
    private readonly Dictionary<PaneId, (string Path, CancellationTokenSource Cancel)> settling = [];
    private readonly Dictionary<PaneId, (string Path, FileIdentity Identity)> identities = [];
    private readonly Dictionary<PaneId, string> identityAsked = [];
    private readonly HashSet<PaneId> checking = [];
    private DispatcherQueueTimer? timer;
    private bool closed;

    public VanishedHost(WindowContext window)
    {
        this.window = window;
        window.Model.PaneChanged += _ => Scan();
        window.WhenClosed(Close);
    }

    public Microsoft.UI.Xaml.FrameworkElement Element => notice.Element;
    public int Steps { get; private set; }
    public int IdentityReads { get; private set; }
    public int HeldForMoves { get; private set; }
    public int Revived { get; private set; }

    /// <summary>Starts the look at the folders once the notice is in the window.</summary>
    public void Start()
    {
        if (timer != null || closed) return;
        timer = notice.Element.DispatcherQueue.CreateTimer();
        timer.Interval = Poll;
        timer.Tick += (_, _) => Tick();
        timer.Start();
        Scan();
    }

    private void Close()
    {
        closed = true;
        timer?.Stop();
        notice.Stop();
        foreach (var entry in settling.Values) entry.Cancel.Cancel();
        settling.Clear();
    }

    public object TestState => new
    {
        steps = Steps, identityReads = IdentityReads, heldForMoves = HeldForMoves, revived = Revived,
        settling = settling.Values.Select(s => s.Path).ToList(),
        identified = identities.Values.Select(i => i.Path).ToList(),
        notices = notice.Shown, noticeOnScreen = notice.Current,
        settleMilliseconds = window.Services.Environment.VanishedSettleMilliseconds,
    };

    /// <summary>Another feature's sentence in this window's notice.</summary>
    public void Say(string message) => notice.Show(message);

    // MARK: watching

    private IEnumerable<PaneState> Panes => window.Model.State.Tabs.SelectMany(t => t.Panes);

    private void Tick()
    {
        if (closed) return;
        foreach (var pane in Panes.ToList())
        {
            if (window.Model.Entries(pane.Id).State != LoadState.Loaded || !checking.Add(pane.Id)) continue;
            var id = pane.Id;
            var path = pane.Path;
            _ = CheckAsync(id, path);
        }
    }

    private async Task CheckAsync(PaneId id, string path)
    {
        try
        {
            var there = await Task.Run(() => Directory.Exists(PathUtil.ForApi(path)));
            if (closed || there || window.Model.State.Pane(id)?.Path != path) return;
            // it is not a folder any more, yet the pane lists it as loaded: list again (the listing answers "not found")
            if (window.Model.Entries(id).State == LoadState.Loaded) await window.Model.ReloadAsync(id);
        }
        finally { checking.Remove(id); }
    }

    private void Scan()
    {
        if (closed) return;
        var model = window.Model;
        foreach (var pane in Panes.ToList())
        {
            var entries = model.Entries(pane.Id);
            switch (entries.State)
            {
                case LoadState.Failed:
                    if (entries.Error is { IsGone: true }) Arm(pane); else Disarm(pane.Id);
                    break;
                case LoadState.Loaded:
                    // it listed as gone and is back before the settle ended: the folder at this path may be another one now
                    if (settling.TryGetValue(pane.Id, out var s) && PathUtil.Same(s.Path, pane.Path)) ForgetIdentity(pane.Id);
                    Disarm(pane.Id);
                    RememberIdentity(pane);
                    break;
                default:
                    // a pane that moved on is not waiting for the folder it left
                    if (settling.TryGetValue(pane.Id, out var w) && !PathUtil.Same(w.Path, pane.Path)) Disarm(pane.Id);
                    break;
            }
        }
        var alive = Panes.Select(p => p.Id).ToHashSet();
        foreach (var id in settling.Keys.Where(k => !alive.Contains(k)).ToList()) Disarm(id);
        foreach (var id in identityAsked.Keys.Where(k => !alive.Contains(k)).ToList()) ForgetIdentity(id);
    }

    private void Arm(PaneState pane)
    {
        if (settling.TryGetValue(pane.Id, out var s) && PathUtil.Same(s.Path, pane.Path)) return;
        Arm(pane.Id, pane.Path, window.Services.Environment.VanishedSettleMilliseconds);
    }

    /// <summary>Looks at <paramref name="path"/> again for the pane in <paramref name="milliseconds"/> (whoever waited before is replaced).</summary>
    private void Arm(PaneId id, string path, int milliseconds)
    {
        if (settling.Remove(id, out var old)) old.Cancel.Cancel();
        var cancel = new CancellationTokenSource();
        settling[id] = (path, cancel);
        _ = WaitAsync(id, path, milliseconds, cancel.Token);
    }

    private async Task WaitAsync(PaneId id, string path, int milliseconds, CancellationToken token)
    {
        try { await Task.Delay(milliseconds, token); }
        catch (OperationCanceledException) { return; }
        if (closed || token.IsCancellationRequested) return;
        await StepAwayAsync(id, path);
    }

    private void Disarm(PaneId id)
    {
        if (settling.Remove(id, out var old)) old.Cancel.Cancel();
    }

    /// <summary>Who the pane's folder is, asked off the UI thread once per folder the pane shows.</summary>
    private void RememberIdentity(PaneState pane)
    {
        if (identities.TryGetValue(pane.Id, out var known) && PathUtil.Same(known.Path, pane.Path)) return;
        if (identityAsked.TryGetValue(pane.Id, out var asked) && PathUtil.Same(asked, pane.Path)) return;
        identityAsked[pane.Id] = pane.Path;
        _ = AskIdentityAsync(pane.Id, pane.Path);
    }

    private async Task AskIdentityAsync(PaneId id, string path)
    {
        var facts = await Task.Run(() => probe.Look(path, followLink: false));
        // the pane went on, or the folder was forgotten and asked about again meanwhile: this answer is nobody's
        if (closed || facts is not { IsDirectory: true, IsLink: false } || !identityAsked.TryGetValue(id, out var asked) || !PathUtil.Same(asked, path)) return;
        identities[id] = (path, facts.Identity);
        IdentityReads++;
    }

    private void ForgetIdentity(PaneId id)
    {
        identities.Remove(id);
        identityAsked.Remove(id);
    }

    // MARK: stepping away

    private async Task StepAwayAsync(PaneId id, string path)
    {
        settling.Remove(id);
        var model = window.Model;
        // the app's own move or trash told the pane first, or the user went somewhere else: leave it alone
        if (model.State.Pane(id) is not { } pane || !PathUtil.Same(pane.Path, path)) return;
        // the listing is the one that said "gone": a pane whose folder lists again (or fails another way) has nothing to step away from
        if (model.Entries(id) is not { State: LoadState.Failed, Error.IsGone: true }) return;

        // the app itself is moving files to another disk: the originals go one by one, and only when all are gone does the
        // journal say where they went. Stepping now would take the pane out of the folder that is about to be followed.
        if (TransferCenter.For(window.Services).All.Any(t => t.Kind == TransferKind.Move))
        {
            HeldForMoves++;
            Arm(id, path, window.Services.Environment.VanishedSettleMilliseconds);
            return;
        }

        var there = await Task.Run(() => Directory.Exists(PathUtil.ForApi(path)));
        if (closed) return;
        if (there)
        {
            // it is back: an undo, a drive that came back, a folder REPLACED at the same path (an atomic save, git checkout).
            // The pane stays; its listing is read afresh — once in a while, never for ever.
            if (revive.Ask(path, DateTime.Now) is { } wait)
            {
                Arm(id, path, wait);
                return;
            }
            Revived++;
            ForgetIdentity(id);
            await model.ReloadAsync(id);
            return;
        }

        var environment = window.Services.Environment;
        FileIdentity? identity = identities.Values.Where(i => PathUtil.Same(i.Path, path)).Select(i => (FileIdentity?)i.Identity).FirstOrDefault();
        var mounts = environment.VolumesDir is { } volumes ? new[] { volumes } : [];
        var resolution = await Task.Run(() => VanishedFolder.Resolve(
            path, identity, environment.Home, mounts, IsFolder, Subfolders, probe));
        // what a rename took where. A pane deep inside the folder that went may find that folder shown by another pane: if IT was
        // renamed, this pane's folder went along
        PathMove? rename = resolution.Moved is { } moved ? new PathMove(path, moved) : null;
        var above = VanishedFolder.GoneFolder(path, resolution.Ancestor);
        if (rename == null && !PathUtil.Same(above, path) && identities.Values.Any(i => PathUtil.Same(i.Path, above)))
        {
            var aboveIdentity = identities.Values.First(i => PathUtil.Same(i.Path, above)).Identity;
            var renamed = await Task.Run(() => VanishedFolder.RenamedFolder(aboveIdentity, resolution.Ancestor, Subfolders, probe));
            if (renamed != null) rename = new PathMove(above, renamed);
        }

        // the world moved on while the disk was asked: only if a pane of this window still shows the dead folder
        if (closed || !Panes.Any(p => PathUtil.Same(p.Path, path))) return;
        var before = Panes.ToDictionary(p => p.Id, p => p.Path);
        var gone = VanishedFolder.GoneFolder(path, resolution.Ancestor);
        if (rename != null)
            await model.FollowMovesAsync([rename]);
        else if (PathUtil.IsInside(path, resolution.Ancestor))
            await model.FollowGoneAsync(gone);
        else
            foreach (var p in Panes.Where(p => PathUtil.Same(p.Path, path)).ToList()) await model.ReplaceAsync(p.Id, resolution.Target);
        Steps += Panes.Count(p => before.TryGetValue(p.Id, out var old) && !PathUtil.Same(old, p.Path));
        notice.Show(VanishedFolder.Message(rename?.From ?? gone, rename?.To));
    }

    private static bool IsFolder(string path)
    {
        try { return Directory.Exists(PathUtil.ForApi(path)); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; }
    }

    private static IEnumerable<string> Subfolders(string folder)
    {
        try
        {
            return Directory.EnumerateDirectories(PathUtil.ForApi(folder)).Select(p => PathUtil.Normalize(p.StartsWith(@"\\?\") ? p[4..] : p)).ToList();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return []; }
    }
}
