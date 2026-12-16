namespace SuperExplorer.Core;

/// <summary>
/// The app's one undo history: 50 steps, in memory. A new step clears Redo; Undo takes the newest step back and registers it for
/// Redo at once; a step that is stale leaves both stacks; a refusal that may pass later puts the step back where it was, so the
/// history is as before. Undo and Redo are not available while a step runs. All on one thread (the UI's); the work in between is
/// the caller's <c>run</c>, which may be on another.
/// </summary>
public sealed class UndoHistory
{
    public const int Levels = 50;

    private readonly List<UndoStep> undo = [];
    private readonly List<UndoStep> redo = [];

    public bool Busy { get; private set; }
    public int Levelled => undo.Count;
    public int Redoable => redo.Count;
    public bool CanUndo => !Busy && undo.Count > 0;
    public bool CanRedo => !Busy && redo.Count > 0;
    public UndoStep? NextUndo => undo.Count > 0 ? undo[^1] : null;
    public UndoStep? NextRedo => redo.Count > 0 ? redo[^1] : null;
    public string UndoTitle => UndoWording.UndoTitle(NextUndo);
    public string RedoTitle => UndoWording.RedoTitle(NextRedo);
    /// <summary>Raised when the lines of the Edit menu may have changed.</summary>
    public event Action? Changed;

    /// <summary>A new operation happened: it can be undone, and what could be redone no longer can.</summary>
    public void Register(UndoStep step)
    {
        redo.Clear();
        undo.Add(step);
        if (undo.Count > Levels) undo.RemoveAt(0);
        Changed?.Invoke();
    }

    public void Clear()
    {
        undo.Clear();
        redo.Clear();
        Changed?.Invoke();
    }

    /// <summary>What a step that ran did to the history (for the caller to tell the user).</summary>
    public sealed record Result(UndoStep Step, UndoDirection Direction, UndoOutcome Outcome);

    public Task<Result?> UndoAsync(Func<UndoStep, UndoDirection, Task<UndoOutcome>> run) => RunAsync(UndoDirection.Undo, run);
    public Task<Result?> RedoAsync(Func<UndoStep, UndoDirection, Task<UndoOutcome>> run) => RunAsync(UndoDirection.Redo, run);

    private async Task<Result?> RunAsync(UndoDirection direction, Func<UndoStep, UndoDirection, Task<UndoOutcome>> run)
    {
        var from = direction == UndoDirection.Undo ? undo : redo;
        var to = direction == UndoDirection.Undo ? redo : undo;
        if (Busy || from.Count == 0) return null;
        var step = from[^1];
        Busy = true;
        Changed?.Invoke();
        UndoOutcome outcome;
        try { outcome = await run(step, direction); }
        finally { Busy = false; }
        if (outcome.Done.Count > 0)
        {
            // what could not go is not part of the step any more; the rest is registered for the other way at once
            step.Items = outcome.Done.ToList();
            step.IsDone = direction == UndoDirection.Redo;
            from.Remove(step);
            to.Add(step);
            if (to.Count > Levels) to.RemoveAt(0);
        }
        else if (outcome.IsStale) from.Remove(step);
        // else: it may work later — the step stays where it was
        Changed?.Invoke();
        return new Result(step, direction, outcome);
    }
}
