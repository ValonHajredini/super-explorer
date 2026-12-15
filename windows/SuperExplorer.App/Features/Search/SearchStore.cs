using System.Diagnostics;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Search;

/// <summary>
/// One window's searches: follows each pane's <see cref="PaneState.Search"/> and keeps one walk per searching pane. The state
/// (text, scope) is the pane's; the hits stream into the pane's entries (<see cref="PaneEntries.SetOverrideAsync"/>), so the list, the
/// status bar, Open, Copy, Rename and drag work on results with no code of their own. A walk is cancelled by every keystroke, and
/// the results of the old one stay on screen until the new one's first batch replaces them.
/// </summary>
public sealed class SearchStore
{
    private const int DebounceMilliseconds = 150, PublishMilliseconds = 250;

    private sealed record RunKey(string Text, SearchScope Scope, bool Skip, string Root, bool Hidden, int Generation);

    private sealed class Session
    {
        public RunKey Key = null!;
        public CancellationTokenSource? Cts;
        public bool Running, Truncated, Shown;
        public int Count, Scanned, Unreadable;
        public string? Problem;
    }

    private readonly WindowContext window;
    private readonly Dictionary<PaneId, Session> sessions = [];
    private int generation;

    public SearchStore(WindowContext window)
    {
        this.window = window;
        window.Model.PaneChanged += Follow;
        window.Services.Journal.Recorded += OnJournal;
        window.PaneNotice = Notice;
        window.WhenClosed(() =>
        {
            window.Model.PaneChanged -= Follow;
            window.Services.Journal.Recorded -= OnJournal;
            foreach (var session in sessions.Values) session.Cts?.Cancel();
            sessions.Clear();
        });
    }

    /// <summary>What a new search of this window starts with (in memory, not saved).</summary>
    public SearchScope DefaultScope { get; set; } = SearchScope.Subfolders;
    public bool DefaultSkipHeavy { get; set; } = true;

    /// <summary>Walks started and walks cut short, for the tests.</summary>
    public int Started { get; private set; }
    public int Cancelled { get; private set; }

    /// <summary>The hits, the status or the scope changed.</summary>
    public event Action? Changed;

    public bool IsSearching(PaneId pane) => window.Model.State.Pane(pane)?.Search != null;

    // MARK: asking

    /// <summary>The text of the search box: starts a search, changes it, or (blank) ends it.</summary>
    public void SetText(PaneId id, string text)
    {
        if (window.Model.State.Pane(id) is not { } pane) return;
        var spec = pane.Search ?? new SearchSpec("", DefaultScope, DefaultSkipHeavy);
        Apply(id, spec with { Text = text });
    }

    public void SetScope(PaneId id, SearchScope scope)
    {
        DefaultScope = scope;
        if (window.Model.State.Pane(id) is { Search: { } spec }) Apply(id, spec with { Scope = scope });
        else window.Model.Announce(id);
    }

    public void SetSkipHeavy(PaneId id, bool on)
    {
        DefaultSkipHeavy = on;
        if (window.Model.State.Pane(id) is { Search: { } spec }) Apply(id, spec with { SkipHeavy = on });
        else window.Model.Announce(id);
    }

    public void Cancel(PaneId id)
    {
        if (window.Model.State.Pane(id) is { Search: { } spec }) Apply(id, spec with { Text = "" });
    }

    private void Apply(PaneId id, SearchSpec spec)
    {
        var pane = window.Model.State.Pane(id)!;
        var before = pane.Selection;
        if (!pane.SetSearch(spec)) return;
        window.Model.Announce(id);
        // closing a search hands the selection back
        if (pane.Search == null && !ReferenceEquals(before, pane.Selection)) window.Model.AnnounceSelection(id);
    }

    // MARK: following the panes

    private void Follow(PaneId id)
    {
        if (window.Model.State.Pane(id) is not { Search: { } spec } pane)
        {
            End(id);
            return;
        }
        var key = new RunKey(spec.Text.Trim(), spec.Scope, spec.SkipHeavy, pane.Path, pane.ShowHidden, generation);
        if (!sessions.TryGetValue(id, out var session))
        {
            session = sessions[id] = new Session();
            Start(id, session, key, debounce: false);
        }
        else if (key != session.Key)
            Start(id, session, key, debounce: session.Key with { Text = key.Text } == key);
        else Changed?.Invoke();
    }

    private void End(PaneId id)
    {
        if (!sessions.Remove(id, out var session)) return;
        if (session.Running) Cancelled++;
        session.Cts?.Cancel();
        if (session.Shown) _ = window.Model.Entries(id).SetOverrideAsync(null);
        Changed?.Invoke();
    }

    /// <summary>Our own file operations change what a search finds: look again.</summary>
    private void OnJournal(JournalEntry entry)
    {
        var queue = window.Root?.DispatcherQueue;
        void Again()
        {
            generation++;
            foreach (var id in sessions.Keys.ToList()) Follow(id);
        }
        if (queue == null || queue.HasThreadAccess) Again();
        else queue.TryEnqueue(Again);
    }

    private string? Notice(PaneId id)
    {
        if (!sessions.TryGetValue(id, out var session) || window.Model.State.Pane(id)?.Search is not { } spec) return null;
        if (session.Problem != null) return session.Problem;
        return session.Running ? "Searching…" : $"Nothing matches “{spec.Text.Trim()}”.";
    }

    // MARK: the walk

    private void Start(PaneId id, Session session, RunKey key, bool debounce)
    {
        if (session.Running) Cancelled++;
        session.Cts?.Cancel();
        var cts = session.Cts = new CancellationTokenSource();
        session.Key = key;
        session.Running = true;
        session.Truncated = false;
        session.Problem = null;
        Started++;
        if (!session.Shown)
        {
            // the folder's rows leave at once; the first hits take their place
            session.Shown = true;
            session.Count = 0;
            _ = window.Model.Entries(id).SetOverrideAsync([]);
        }
        Changed?.Invoke();
        _ = RunAsync(id, session, key, cts, debounce);
    }

    private async Task RunAsync(PaneId id, Session session, RunKey key, CancellationTokenSource cts, bool debounce)
    {
        var token = cts.Token;
        try
        {
            if (debounce) await Task.Delay(DebounceMilliseconds, token);
            var fresh = new List<FileEntry>();
            var swapped = false;
            var clock = Stopwatch.StartNew();
            long lastPublish = -PublishMilliseconds;

            async Task Publish()
            {
                swapped = true;
                lastPublish = clock.ElapsedMilliseconds;
                session.Count = fresh.Count;
                await window.Model.Entries(id).SetOverrideAsync(fresh.ToArray());
                Changed?.Invoke();
            }

            await foreach (var e in Events(session, key, token))
            {
                if (token.IsCancellationRequested) return;
                if (e.Kind == SearchEventKind.Hits)
                {
                    fresh.AddRange(e.Hits);
                    if (!swapped || clock.ElapsedMilliseconds - lastPublish >= PublishMilliseconds) await Publish();
                    continue;
                }
                if (e.Summary is { } summary)
                {
                    session.Truncated = summary.Truncated;
                    session.Scanned = summary.FoldersScanned;
                    session.Unreadable = summary.Unreadable;
                }
                if (token.IsCancellationRequested) return;
                await Publish();
                if (token.IsCancellationRequested) return;
                session.Running = false;
                Changed?.Invoke();
                // a list with nothing to show says why
                if (fresh.Count == 0) window.Model.Announce(id);
            }
        }
        catch (OperationCanceledException) { }
    }

    private async IAsyncEnumerable<SearchEvent> Events(
        Session session, RunKey key, [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken token)
    {
        var environment = window.Services.Environment;
        var request = new SearchRequest(key.Root, key.Text, key.Scope, key.Skip, key.Hidden) { KindOf = ShellTypeNames.For };
        if (key.Scope == SearchScope.ThisPc)
        {
            if (environment.SearchRoot is { } stand)
            {
                // under test: a fixture folder stands in for the index (never the real one)
                request = request with { Root = stand, Scope = SearchScope.Subfolders, SkipHeavy = false };
            }
            else
            {
                var answer = await Task.Run(() =>
                {
                    var hits = WindowsSearchIndex.Query(key.Text, request.MaxResults, key.Hidden, token, out var problem);
                    return (hits, problem);
                }, token);
                session.Problem = answer.problem;
                yield return new SearchEvent(SearchEventKind.Hits, answer.hits);
                yield return new SearchEvent(SearchEventKind.Done, [],
                    new SearchSummary(answer.hits.Count >= request.MaxResults, 0, 0, false, answer.hits.Count));
                yield break;
            }
        }
        await foreach (var e in SearchEngine.Run(request, token)) yield return e;
    }

    // MARK: what the window shows

    /// <summary>The status line for a pane, or null when it is not searching.</summary>
    public string? Status(PaneId id)
    {
        if (!sessions.TryGetValue(id, out var session) || window.Model.State.Pane(id) is not { Search: { } spec } pane) return null;
        if (session.Problem != null) return session.Problem;
        var rootName = PathUtil.IsRoot(pane.Path) ? pane.Path : PathUtil.Name(pane.Path);
        return SearchText.Status(session.Count, session.Running, session.Truncated, spec.Scope, rootName);
    }

    public object Describe(PaneId id)
    {
        var pane = window.Model.State.Pane(id);
        sessions.TryGetValue(id, out var session);
        return new
        {
            active = pane?.Search != null,
            text = pane?.Search?.Text,
            scope = (pane?.Search?.Scope ?? DefaultScope).ToString().ToLowerInvariant(),
            skipHeavy = pane?.Search?.SkipHeavy ?? DefaultSkipHeavy,
            running = session?.Running ?? false,
            count = session?.Count ?? 0,
            truncated = session?.Truncated ?? false,
            scanned = session?.Scanned ?? 0,
            unreadable = session?.Unreadable ?? 0,
            status = Status(id),
            problem = session?.Problem,
            started = Started,
            cancelled = Cancelled,
            overridden = pane != null && window.Model.Entries(id).IsOverridden,
            defaults = new { scope = DefaultScope.ToString().ToLowerInvariant(), skipHeavy = DefaultSkipHeavy },
        };
    }
}
