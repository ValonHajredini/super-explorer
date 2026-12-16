using System.Diagnostics;
using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Transfers;

/// <summary>One copy, move or duplicate as the UI knows it.</summary>
public sealed class Transfer
{
    private readonly Stopwatch clock = Stopwatch.StartNew();
    private readonly TransferRate rate = new();
    private readonly string destination;

    internal Transfer(int id, TransferKind kind, int items, string destination, TransferTracker tracker, Task<TransferTicket> arrival)
    {
        (Id, Kind, ItemCount, Tracker, Arrival) = (id, kind, items, tracker, arrival);
        this.destination = destination;
    }

    public int Id { get; }
    public TransferKind Kind { get; }
    public int ItemCount { get; }
    public TransferTracker Tracker { get; }
    internal Task<TransferTicket> Arrival { get; }

    public TransferSnapshot Snapshot { get; private set; } = new();
    /// <summary>Has it run long enough to be shown? One over sooner never appears.</summary>
    public bool IsVisible { get; private set; }
    public double VisibleAfterMilliseconds { get; private set; }
    public string? TimeLeft { get; private set; }

    public string Title => TransferText.Title(Kind, ItemCount, PathUtil.Name(destination));
    public bool IsCancelling => Tracker.IsCancelled;
    public double? Fraction => TransferText.Fraction(Snapshot);
    public string Line => IsCancelling ? "Cancelling…" : TransferText.ProgressLine(Snapshot, Kind, TimeLeft);

    internal void Look()
    {
        Snapshot = Tracker.Snapshot;
        var elapsed = clock.Elapsed;
        rate.Add(Snapshot.BytesDone, elapsed.TotalSeconds);
        TimeLeft = Snapshot.BytesTotal is { } total && elapsed >= TransferText.TimeLeftAfter && Snapshot.BytesDone > 0
            && rate.SecondsLeft(total - Snapshot.BytesDone) is { } seconds ? TransferText.TimeLeft(seconds) : null;
        if (!IsVisible && elapsed >= TransferText.ShowAfter)
        {
            IsVisible = true;
            VisibleAfterMilliseconds = elapsed.TotalMilliseconds;
        }
    }
}

/// <summary>
/// Every copy, move and duplicate of the app runs through here. Transfers that share no folder run side by side; those that touch
/// the same folders take turns (<see cref="TransferLanes"/>). One that has run 0.4 s is shown: the ring in every window's toolbar
/// and the progress on its taskbar button. It belongs to the app, not to a window. All on the UI thread.
/// </summary>
public sealed class TransferCenter
{
    private static readonly ConditionalWeakTable<AppServices, TransferCenter> Centers = [];
    public static TransferCenter For(AppServices services) => Centers.GetValue(services, s => new TransferCenter(s));

    private readonly AppServices services;
    private readonly TransferLanes lanes = new();
    private readonly TaskbarProgress taskbar = new();
    private readonly List<Transfer> transfers = [];
    private readonly List<WindowContext> contexts = [];
    private readonly Dictionary<nint, (TaskbarState State, int Permille)> onTaskbar = [];
    private DispatcherQueueTimer? timer;
    private int last;

    private TransferCenter(AppServices services) => this.services = services;

    /// <summary>Something a ring or a row shows may have changed.</summary>
    public event Action? Changed;

    /// <summary>Running and waiting, in the order they started.</summary>
    public IReadOnlyList<Transfer> All => transfers;
    public IReadOnlyList<Transfer> Visible => transfers.Where(t => t.IsVisible).ToList();
    /// <summary>How many were ever shown (tests: a quick copy never is).</summary>
    public int ShownCount { get; private set; }
    public TaskbarState TaskbarState { get; private set; }
    public double TaskbarFraction { get; private set; }
    /// <summary>What the system answered last time the taskbar was told (0 = taken).</summary>
    public int TaskbarResult { get; private set; }

    /// <summary>How far along everything shown and running is; null when any of it has no honest percentage.</summary>
    public double? OverallFraction
    {
        get
        {
            var running = Visible.Where(t => !t.Snapshot.IsWaiting).ToList();
            if (running.Count == 0 || running.Any(t => t.Fraction == null)) return null;
            double done = 0, total = 0;
            foreach (var transfer in running)
            {
                var weight = Math.Max(1, transfer.Snapshot.BytesTotal ?? 1);
                done += weight * transfer.Fraction!.Value;
                total += weight;
            }
            return done / total;
        }
    }

    /// <summary>A tab whose window's taskbar button shows the progress.</summary>
    internal void Follow(WindowContext context)
    {
        contexts.Add(context);
        context.WhenClosed(() => contexts.Remove(context));
    }

    /// <summary>
    /// The user asked for a transfer. Synchronous, so turns are given in the order of the user's actions; then
    /// <see cref="RunAsync"/>.
    /// </summary>
    public Transfer Begin(TransferKind kind, IReadOnlyList<string> sources, string destination)
    {
        var tracker = new TransferTracker(services.Environment.CopyThrottleMilliseconds);
        var items = sources.Distinct(PathUtil.Comparer).Count();
        var transfer = new Transfer(++last, kind, items, destination, tracker, lanes.ArriveAsync(sources, destination, Resolve));
        transfers.Add(transfer);
        if (timer == null)
        {
            timer = DispatcherQueue.GetForCurrentThread().CreateTimer();
            timer.Interval = TimeSpan.FromMilliseconds(100);
            timer.Tick += (_, _) => Beat();
        }
        timer.Start();
        return transfer;
    }

    /// <summary>
    /// Runs <paramref name="work"/> when it is the transfer's turn. The transfers waiting for this one start only after it has
    /// returned, so record the journal in it. A transfer cancelled while it waited still runs its work, with a tracker that says
    /// cancelled.
    /// </summary>
    public async Task RunAsync(Transfer transfer, Func<TransferTracker, Task> work)
    {
        TransferTicket? ticket = null;
        try
        {
            ticket = await transfer.Arrival;
            if (ticket.IsWaiting) transfer.Tracker.SetWaiting(true);
            await lanes.ReadyAsync(ticket, transfer.Tracker.Token);
            transfer.Tracker.SetWaiting(false);
            await work(transfer.Tracker);
        }
        finally
        {
            transfers.Remove(transfer);
            if (ticket != null) lanes.Release(ticket);
            services.Log.Write($"transfer {transfer.Id} over{(transfer.IsCancelling ? " (cancelled)" : "")}");
            Beat();
        }
    }

    public void Cancel(int id)
    {
        transfers.FirstOrDefault(t => t.Id == id)?.Tracker.Cancel();
        Beat();
    }

    /// <summary>
    /// The app is closing: every transfer stops at its next chunk. The engine's threads are foreground threads, so the process
    /// stays until each has removed what it had half written.
    /// </summary>
    public void CancelAll()
    {
        timer?.Stop();
        foreach (var transfer in transfers.ToList())
        {
            services.Log.Write($"transfer {transfer.Id} cancelled: the app is closing");
            transfer.Tracker.Cancel();
        }
    }

    /// <summary>A disk that does not answer (a dead network share) must not hold up the order for long.</summary>
    private static string Resolve(string path)
    {
        var real = Task.Run(() => RealPaths.Of(path));
        return real.Wait(TimeSpan.FromSeconds(1)) ? real.Result : path;
    }

    private void Beat()
    {
        foreach (var transfer in transfers)
        {
            var was = transfer.IsVisible;
            transfer.Look();
            if (!was && transfer.IsVisible) ShownCount++;
        }
        if (transfers.Count == 0) timer?.Stop();
        ShowOnTaskbar();
        Changed?.Invoke();
    }

    private void ShowOnTaskbar()
    {
        var fraction = OverallFraction;
        var state = !transfers.Any(t => t.IsVisible) ? TaskbarState.None
            : fraction == null ? TaskbarState.Indeterminate : TaskbarState.Normal;
        var shown = (state, (int)Math.Round((fraction ?? 0) * 1000));
        (TaskbarState, TaskbarFraction) = (state, fraction ?? 0);
        foreach (var window in contexts.Select(c => c.Host?.Handle ?? 0).Where(h => h != 0).Distinct().ToList())
        {
            // a window that never showed progress has nothing to take back
            if (onTaskbar.GetValueOrDefault(window) == shown) continue;
            onTaskbar[window] = shown;
            TaskbarResult = taskbar.Set(window, state, fraction ?? 0);
        }
    }
}
