namespace SuperExplorer.Core;

/// <summary>
/// The one place that turns the file journal into "a folder moved" and "a folder went to the Recycle Bin" for everything that keeps
/// a path (panes, favourites, groups, the Drop Stack, launcher sets, per-folder memories). A new store adds ONE
/// <see cref="Register"/> call and needs nothing else: it hears every move and rename the app makes, an undo's and a redo's too
/// (<see cref="JournalEntry.IsReplay"/>), right after the operation landed.
/// </summary>
public sealed class FollowMoves
{
    public delegate void MovesHandler(IReadOnlyList<PathMove> moves, JournalEntry entry);
    public delegate void TrashedHandler(IReadOnlyList<string> trashed, JournalEntry entry);

    private sealed record Follower(string Id, MovesHandler? OnMoves, TrashedHandler? OnTrashed, bool Immediate);

    private readonly List<Follower> followers = [];

    /// <summary>Runs a handler later, on the thread that owns the stores (the UI thread). Unset = at once, where the journal recorded.</summary>
    public Action<Action> Post { get; set; } = action => action();
    /// <summary>True on the thread the handlers must run on; with <see cref="Post"/>, lets an immediate handler run inline.</summary>
    public Func<bool> OnOwnerThread { get; set; } = () => true;
    /// <summary>Handlers that threw (a follower must never keep the others from hearing).</summary>
    public int Failures { get; private set; }

    public IReadOnlyList<string> Ids => followers.Select(f => f.Id).ToList();

    /// <summary>
    /// <paramref name="immediate"/>: run inside the call that recorded when that is already the owner thread, not a turn later
    /// (the Drop Stack must hear its own transfer's entries while it is still holding them back). Handlers run in registration order.
    /// </summary>
    public void Register(string id, MovesHandler? onMoves = null, TrashedHandler? onTrashed = null, bool immediate = false)
    {
        followers.RemoveAll(f => f.Id == id);
        followers.Add(new Follower(id, onMoves, onTrashed, immediate));
    }

    /// <summary>Starts listening to the journal.</summary>
    public void Attach(FileJournal journal) => journal.Recorded += Handle;

    /// <summary>What an entry moved: item by item, from → to; nothing for an item that stayed.</summary>
    public static IReadOnlyList<PathMove> MovesOf(JournalEntry entry) => entry.Op is JournalOp.Move or JournalOp.Rename
        ? entry.Items.Where(i => i.From != null && i.To != null && !string.Equals(i.From, i.To, StringComparison.Ordinal))
            .Select(i => new PathMove(i.From!, i.To!)).ToList()
        : [];

    /// <summary>What an entry took away from where it was: the Recycle Bin, or for good.</summary>
    public static IReadOnlyList<string> TrashedBy(JournalEntry entry) => entry.Op is JournalOp.Recycle or JournalOp.Delete
        ? entry.Items.Select(i => i.From).OfType<string>().ToList()
        : [];

    public void Handle(JournalEntry entry)
    {
        var moves = MovesOf(entry);
        var trashed = TrashedBy(entry);
        if (moves.Count == 0 && trashed.Count == 0) return;
        foreach (var follower in followers.ToList())
        {
            if ((moves.Count == 0 || follower.OnMoves == null) && (trashed.Count == 0 || follower.OnTrashed == null)) continue;
            void Run()
            {
                try
                {
                    if (moves.Count > 0) follower.OnMoves?.Invoke(moves, entry);
                    if (trashed.Count > 0) follower.OnTrashed?.Invoke(trashed, entry);
                }
                catch (Exception error) when (error is not OutOfMemoryException) { Failures++; }
            }
            if (follower.Immediate && OnOwnerThread()) Run();
            else Post(Run);
        }
    }
}
