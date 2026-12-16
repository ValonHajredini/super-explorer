namespace SuperExplorer.Core;

/// <summary>
/// "Follow folder": what one terminal knows about where it and its file pane are, so that a move of one is told to the other
/// exactly once and nothing goes back and forth (the Mac's TerminalFollow.swift).
/// </summary>
public sealed class TerminalFollow(string shellFolder)
{
    private PaneId? pane;
    private string? paneFolder;

    /// <summary>Where the shell was last seen.</summary>
    public string ShellFolder { get; private set; } = shellFolder;
    /// <summary>The folder the shell was asked to go to and has not arrived in yet.</summary>
    public string? Requested { get; private set; }
    /// <summary>The pane moved again while a request was on its way: asked for at the next prompt.</summary>
    public string? Pending { get; private set; }

    private static bool Same(string? a, string? b) => a == null || b == null ? a == b : PathUtil.Same(a, b);

    /// <summary>
    /// The shell is in <paramref name="folder"/> now. True = the file pane (at <paramref name="paneIsAt"/>) should go there too.
    /// <paramref name="userActed"/> false = nobody has typed yet: a <c>cd</c> in a startup file moves nothing.
    /// </summary>
    public bool ShellMoved(string folder, string? paneIsAt, bool follow, bool userActed)
    {
        if (Same(folder, ShellFolder)) return false;
        ShellFolder = folder;
        // the arrival of our own request (the pane is there already, or on its way somewhere newer)
        if (Same(folder, Requested))
        {
            Requested = null;
            return false;
        }
        Requested = null;
        Pending = null; // the user went somewhere: what the pane did before that is old news
        return follow && userActed && paneIsAt != null && !Same(paneIsAt, folder);
    }

    /// <summary>
    /// The followed pane is <paramref name="id"/> and shows <paramref name="folder"/>. Returns the folder the shell has to be asked
    /// for, if the pane MOVED (another pane taking over as partner is not a move) and the shell is not there or headed there.
    /// </summary>
    public string? PaneShows(PaneId? id, string? folder, bool follow)
    {
        var moved = id != null && id == pane && !Same(folder, paneFolder);
        pane = id;
        paneFolder = folder;
        return moved && follow && folder != null && !Same(folder, Pending ?? Requested ?? ShellFolder) ? folder : null;
    }

    /// <summary>The request was sent.</summary>
    public void Asked(string folder) => (Requested, Pending) = (folder, null);

    /// <summary>A request is on its way: ask for this one when it has arrived.</summary>
    public void AskLater(string folder) => Pending = folder;

    /// <summary>It could not be told now: the move is not made up for later.</summary>
    public void Refused() => (Requested, Pending) = (null, null);

    /// <summary>A prompt is up: the request that had to wait for it, if it still says something new.</summary>
    public string? TakePending()
    {
        var waiting = Pending;
        (Requested, Pending) = (null, null); // the request before it did not arrive (a failed cd): over either way
        return Same(waiting, ShellFolder) ? null : waiting;
    }
}
