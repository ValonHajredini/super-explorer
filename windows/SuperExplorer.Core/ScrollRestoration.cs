namespace SuperExplorer.Core;

/// <summary>
/// The view's half of "Back and Forward bring a folder back where it was left": tell it about every change of the pane, and apply
/// what <see cref="Settle"/> hands back once the folder's rows are in — a folder read from disk has them a moment later.
/// </summary>
public sealed class ScrollRestoration
{
    /// <summary><see cref="State"/> null = start at the top (a fresh folder, or Up), then show the selection.</summary>
    public sealed record Step(ScrollState? State);

    private string? folder;
    private Step? pending;

    /// <summary>A restore is waiting for the rows.</summary>
    public bool IsPending => pending != null;

    /// <summary>The first call and every change of folder starts a restore; the same folder again changes nothing.</summary>
    public void FolderChanged(string path, ScrollState? remembered, string viewMode)
    {
        if (folder != null && PathUtil.Comparer.Equals(folder, path)) return;
        folder = path;
        pending = new Step(remembered?.ViewMode == viewMode ? remembered : null);
    }

    /// <summary>The step to take now, once: null while the rows are not in yet or when nothing is pending.</summary>
    public Step? Settle(bool rowsAreIn)
    {
        if (!rowsAreIn || pending is not { } step) return null;
        pending = null;
        return step;
    }
}
