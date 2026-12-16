using SuperExplorer.Core;

namespace SuperExplorer.App.Features.OpenFromOutside;

/// <summary>
/// Folders and files handed to the app from outside: its own command line and the command lines of later launches. Each hand-over is
/// read off the UI thread, turned into <see cref="OpenTarget"/>s (<see cref="OpenPaths"/>) and held in an <see cref="OpenQueue{T}"/>
/// until the saved windows are back; after that they go to <see cref="WindowManager.OpenTargets"/> at once.
/// </summary>
public sealed class OutsideRequests
{
    /// <summary>The one of this process (made in <c>Program.Main</c>, before any window).</summary>
    public static OutsideRequests Shared { get; } = new();

    private readonly OpenQueue<OpenTarget> queue = new();
    private readonly object gate = new();
    private Task chain = Task.CompletedTask;
    private readonly List<Batch> batches = [];

    /// <summary>What was handed over, kept only for the test driver.</summary>
    public bool Recording { get; set; }
    public IReadOnlyList<Batch> Batches { get { lock (gate) return [.. batches]; } }
    public bool IsReady => queue.IsReady;
    public int Held => queue.Held;

    public sealed record Batch(IReadOnlyList<string> Arguments, IReadOnlyList<OpenTarget> Targets);

    /// <summary>What ends the app (set by the window manager once it can); a quit asked for before that waits for it.</summary>
    public Action? QuitRequested { get { lock (gate) return quit; } set { lock (gate) { quit = value; if (value != null && quitAsked) value(); } } }
    private Action? quit;
    private bool quitAsked;

    /// <summary>The installer (<c>SuperExplorer.exe --quit</c>) asks the running app to end.</summary>
    public void RequestQuit()
    {
        Action? run;
        lock (gate) { quitAsked = true; run = quit; }
        run?.Invoke();
    }

    /// <summary>A hand-over: what it names is read and queued, in the order the hand-overs came.</summary>
    public void Receive(HandOver message)
    {
        lock (gate)
        {
            chain = chain.ContinueWith(_ =>
            {
                var targets = OpenPaths.Classify(OpenPaths.ParseArguments(message.Arguments, message.WorkingFolder), Probe);
                if (Recording) lock (gate) batches.Add(new Batch(message.Arguments, targets));
                queue.Add(targets);
            }, TaskScheduler.Default);
        }
    }

    /// <summary>Everything handed over so far has been read.</summary>
    public Task Settled() { lock (gate) return chain; }

    /// <summary>The saved windows are back: from now on targets go to <paramref name="deliver"/> (what waited comes first).</summary>
    public void Ready(Action<IReadOnlyList<OpenTarget>> deliver) => queue.Ready(deliver);

    /// <summary>Disk work: runs on a pool thread. A path may be a share that answers slowly.</summary>
    private static PathKind Probe(string path)
    {
        try
        {
            var api = PathUtil.ForApi(path);
            if (Directory.Exists(api)) return PathKind.Folder;
            return File.Exists(api) ? PathKind.File : PathKind.Missing;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
        {
            return PathKind.Missing;
        }
    }
}
