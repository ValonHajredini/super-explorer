using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Follow;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Undo;

/// <summary>
/// Edit ▸ Undo / Redo (Ctrl+Z; Ctrl+Y and Ctrl+Shift+Z redo) for every copy, move, rename, new item and delete made in the app. One
/// history for the whole app (<see cref="UndoCenter"/>); a text box that is being typed in keeps its own Ctrl+Z.
/// </summary>
public sealed class UndoFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.Overlays.Add(new OverlayContribution("undo.host", 6, window =>
        {
            UndoCenter.For(window.Services);
            return null;
        }));

        Command Make(string id, int order, string title, string? keys, bool menu, Func<UndoCenter, bool> can,
            Func<UndoCenter, WindowContext, Task> run, Func<UndoCenter, string> text) =>
            new(id, order, title, context => run(UndoCenter.For(context.Window.Services), context.Window))
            {
                Menu = menu ? new MenuPlacement("Edit", -2) : null,
                Keys = keys == null ? null : KeyChord.Parse(keys),
                When = context => can(UndoCenter.For(context.Window.Services)),
                MenuTitle = context => text(UndoCenter.For(context.Window.Services)),
            };

        app.Commands.Add(Make("edit.undo", 1, "Undo", "ctrl+z", true, c => c.History.CanUndo, (c, w) => c.UndoAsync(w), c => c.History.UndoTitle));
        app.Commands.Add(Make("edit.redo", 2, "Redo", "ctrl+y", true, c => c.History.CanRedo, (c, w) => c.RedoAsync(w), c => c.History.RedoTitle));
        // Ctrl+Shift+Z is the other redo key; the menu shows one line
        app.Commands.Add(Make("edit.redo-alt", 3, "Redo", "ctrl+shift+z", false, c => c.History.CanRedo, (c, w) => c.RedoAsync(w), c => c.History.RedoTitle));

        app.TestStates.Add(new TestStateContribution("undo", 40, window =>
        {
            var center = UndoCenter.For(window.Services);
            return new
            {
                canUndo = center.History.CanUndo,
                canRedo = center.History.CanRedo,
                undoTitle = center.History.UndoTitle,
                redoTitle = center.History.RedoTitle,
                busy = center.History.Busy,
                levels = center.History.Levelled,
                redoLevels = center.History.Redoable,
                recorded = center.Recorded,
                captured = center.Captured,
                told = center.Told.ToList(),
                log = center.Log.TakeLast(30).ToList(),
            };
        }));
    }
}

/// <summary>The app's one undo: listens to the journal, keeps the history, runs steps off the UI thread and tells the user what could not be done.</summary>
public sealed class UndoCenter
{
    private static readonly ConditionalWeakTable<AppServices, UndoCenter> Centers = [];
    public static UndoCenter For(AppServices services) => Centers.GetValue(services, s => new UndoCenter(s));

    private readonly AppServices services;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private readonly IUndoDisk disk;
    private Task chain = Task.CompletedTask;

    private UndoCenter(AppServices services)
    {
        this.services = services;
        disk = new UndoDisk(services.TestRecycleBin, services.Environment.Home);
        services.Journal.Recorded += entry =>
        {
            if (queue.HasThreadAccess) Capture(entry);
            else queue.TryEnqueue(() => Capture(entry));
        };
        History.Changed += Roster.CommandStateChanged;
    }

    public UndoHistory History { get; } = new();
    /// <summary>Operations journaled (not replays), and how many of them became a step: a test waits on <see cref="Captured"/>, never sleeps.</summary>
    public int Recorded { get; private set; }
    public int Captured { get; private set; }
    public List<string> Told { get; } = [];
    public List<string> Log { get; } = [];

    /// <summary>The identities are taken right after the operation, off the UI thread, one entry at a time in the order they happened.</summary>
    private void Capture(JournalEntry entry)
    {
        if (entry.IsReplay) return;
        Recorded++;
        chain = CaptureAsync(entry, chain);
    }

    private async Task CaptureAsync(JournalEntry entry, Task previous)
    {
        try { await previous; } catch (Exception) { }
        UndoStep? step = null;
        try { step = await Task.Run(() => UndoCapture.Capture(entry, disk)); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Log.Add($"capture {entry.Id}: {error.Message}"); }
        if (step == null)
        {
            Log.Add($"entry {entry.Id} {entry.Op}: not undoable");
            return;
        }
        History.Register(step);
        Captured++;
        Log.Add($"entry {entry.Id} {entry.Op}: {UndoWording.UndoTitle(step)}");
    }

    public Task UndoAsync(WindowContext window) => RunAsync(window, UndoDirection.Undo);
    public Task RedoAsync(WindowContext window) => RunAsync(window, UndoDirection.Redo);

    private async Task RunAsync(WindowContext window, UndoDirection direction)
    {
        // an operation that was only just done has to be captured before its Undo can run
        await chain;
        Task<UndoOutcome> Work(UndoStep step, UndoDirection d)
        {
            // the folders being undone are not held by a watch: a rename or a move needs them free
            var folders = step.Items.SelectMany(i => new[] { i.Done.Path, i.Undone.Path }).OfType<string>()
                .SelectMany(p => new[] { p, PathUtil.Parent(p) }).Distinct(PathUtil.Comparer).ToList();
            var release = services.Directories.ReleaseWatches(folders);
            return Task.Run(() =>
            {
                try { return UndoEngine.Apply(step, d, disk); }
                finally { release.Dispose(); }
            });
        }
        var result = direction == UndoDirection.Undo ? await History.UndoAsync(Work) : await History.RedoAsync(Work);
        if (result == null) return;
        var outcome = result.Outcome;
        Log.Add($"{direction}: {result.Step.Op} done {outcome.Done.Count}, refused {outcome.Failures.Count}");
        // an undo's own record: followers (panes, groups…) hear of it, a new undo step is not made of it
        foreach (var (op, items) in outcome.Replays) services.Journal.Record(op, items, isReplay: true);
        await SelectArrivalsAsync(window, outcome.Arrivals(direction));
        if (outcome.Failures.Count > 0)
        {
            var sentences = outcome.Failures.Select(UndoWording.Sentence).Distinct().ToList();
            var title = UndoWording.Title(direction, result.Step);
            Told.Add(title + " " + string.Join(" ", sentences));
            await window.TellAsync(title, string.Join("\n", sentences));
        }
    }

    /// <summary>What an undo put back is selected in the active pane, as Explorer does, when that pane shows its folder.</summary>
    private static async Task SelectArrivalsAsync(WindowContext window, IReadOnlyList<string> arrivals)
    {
        if (arrivals.Count == 0 || window.IsClosed) return;
        var pane = window.Model.ActivePane;
        var here = arrivals.Where(p => PathUtil.Same(PathUtil.Parent(p), pane.Path)).ToList();
        await window.Model.ReloadAsync(pane.Id);
        if (here.Count > 0) window.Model.SetSelection(pane.Id, here);
    }
}
