using Microsoft.UI.Dispatching;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Terminal;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Tabs;

/// <summary>
/// Every window of the app: opens them, brings the last session back and writes it down as things change. All on the UI thread.
/// </summary>
public sealed class WindowManager(AppServices services, AppRegistry registry)
{
    /// <summary>How long after a change the session is written.</summary>
    private static readonly TimeSpan SaveDelay = TimeSpan.FromMilliseconds(350);
    /// <summary>How long the launch waits to hear whether the saved folders still exist (a dead network share takes its time).</summary>
    private static readonly TimeSpan SanitizeWait = TimeSpan.FromSeconds(2);

    private readonly SessionFile file = new(services.Environment.UserData);
    private readonly List<TabWindow> windows = [];
    /// <summary>The same windows, back to front.</summary>
    private readonly List<TabWindow> stacking = [];
    private DispatcherQueueTimer? timer;
    private long generation;
    /// <summary>Nothing is written before the session is back, nor after the app has said its last word.</summary>
    private bool recording;

    public AppServices Services => services;

    /// <summary>The manager listens for the choices that reach every open pane (hidden files).</summary>
    public void ListenToPreferences() => services.Preferences.Changed += OnPreferences;

    private void OnPreferences(AppPreferences old, AppPreferences now)
    {
        if (old.ShowHidden == now.ShowHidden) return;
        // every open pane at once; ctrl+H still changes one pane afterwards
        foreach (var window in windows)
            foreach (var tab in window.Tabs)
                foreach (var pane in tab.Context.Model.State.Tabs.SelectMany(t => t.Panes).ToList())
                    _ = tab.Context.Model.SetShowHiddenAsync(pane.Id, now.ShowHidden);
        Changed();
    }

    /// <summary>A first tab with nothing to copy: what the preferences give it.</summary>
    internal BrowserState Fresh(string path)
    {
        var preferences = services.Preferences.Current;
        var view = preferences.DefaultView is { } id && PaneViewModes.IsFolderView(id) && registry.Views[id] != null ? id : "list";
        return new BrowserState(path, view, showHidden: preferences.ShowHidden);
    }

    /// <summary>
    /// The folder a new window or tab opens on (Settings ▸ General) — the gone one says so. The notice is shown by the caller
    /// once the tab is there.
    /// </summary>
    internal async Task<(string Path, string? Notice)> NewFolderAsync(WindowContext from)
    {
        var preferences = services.Preferences.Current;
        var current = from.Model.ActivePane.Path;
        if (preferences.NewWindows == NewWindowFolder.Current) return (current, null);
        return await Task.Run(() => NewWindowRules.Resolve(preferences, current, services.Environment.Home,
            p => Directory.Exists(PathUtil.ForApi(p))));
    }

    /// <summary>New tab (Ctrl+T, the + button): on the folder the preferences name.</summary>
    public async Task NewTabAsync(WindowContext from)
    {
        var (path, notice) = await NewFolderAsync(from);
        from.Host?.OpenTab(path, from);
        if (notice != null) { services.Preferences.LastNotice = notice; _ = from.TellAsync("New tab", notice); }
    }

    /// <summary>New window (Ctrl+N): on the folder the preferences name.</summary>
    public async Task NewWindowAsync(WindowContext from)
    {
        var (path, notice) = await NewFolderAsync(from);
        OpenWindow(path, from);
        if (notice != null) { services.Preferences.LastNotice = notice; _ = from.TellAsync("New window", notice); }
    }
    public AppRegistry Registry => registry;
    /// <summary>In the order they were opened.</summary>
    public IReadOnlyList<TabWindow> Windows => windows;
    /// <summary>A tab was made (the test driver listens to its input).</summary>
    public event Action<WindowContext>? TabCreated;

    internal void Created(WindowContext context) => TabCreated?.Invoke(context);

    /// <summary>The state of a new tab on <paramref name="path"/>: shown the way <paramref name="from"/>'s active pane is.</summary>
    internal static BrowserState StateFor(string path, WindowContext from)
    {
        var pane = from.Model.ActivePane;
        var preferences = from.Services.Preferences.Current;
        // a default view is the view new tabs start in; none = the one of the tab they come from
        var view = preferences.DefaultView is { } id && PaneViewModes.IsFolderView(id) && from.Registry.Views[id] != null ? id
            : pane.ListsFolder ? pane.ViewMode : PaneViewModes.List;
        var state = new BrowserState(path, view, pane.ShowHidden);
        state.SetSort(state.ActivePane.Id, pane.Sort);
        return state;
    }

    // MARK: launch

    /// <summary>The saved windows and tabs, or one window on the start folder.</summary>
    public async Task StartAsync()
    {
        var environment = services.Environment;
        ListenToPreferences();
        var saved = await Task.Run(() => file.Read()?.RestorableWindows ?? []);
        if (saved.Count > 0) saved = await SanitizeAsync(saved);

        var screens = Screens();
        var moved = 0;
        foreach (var window in saved)
        {
            var tabs = window.Tabs.Select(BrowserState.Restore).ToList();
            var made = tabs.OfType<BrowserState>().ToList();
            if (made.Count == 0) continue;
            var lost = WindowPlacement.ReachableScreen(window.Frame, screens) == null;
            var frame = WindowPlacement.Place(window.Frame, screens, lost ? moved++ : 0);
            Open(made, window.ValidSelectedTab, frame, window.IsMaximized);
        }
        // folders named on the command line replace the default window: they open it themselves
        await Features.OpenFromOutside.OutsideRequests.Shared.Settled();
        if (windows.Count == 0 && Features.OpenFromOutside.OutsideRequests.Shared.Held == 0)
            Open([Fresh(environment.StartPath)], 0, null, false);
        recording = true;
        Changed();

        // the saved windows are back: what was handed over meanwhile opens now, and everything later at once
        var queue = DispatcherQueue.GetForCurrentThread();
        Features.OpenFromOutside.OutsideRequests.Shared.Ready(targets => queue.TryEnqueue(() => OpenTargets(targets)));
        Features.OpenFromOutside.OutsideRequests.Shared.QuitRequested = () => queue.TryEnqueue(Exit); // the installer: no question about a busy terminal
    }

    /// <summary>
    /// Folders handed over from outside, as tabs of the front window — chained, each right after the one before, the last one showing —
    /// or, with no window open, a window of their own. A target with a file has the file selected.
    /// </summary>
    public void OpenTargets(IReadOnlyList<OpenTarget> targets)
    {
        if (targets.Count == 0) return;
        BrowserState StateOf(OpenTarget target, WindowContext? from)
        {
            var state = from != null ? StateFor(target.Folder, from) : Fresh(target.Folder);
            if (target.SelectItem is { } item) state.ActivePane.SetSelection([item], item);
            return state;
        }

        var front = stacking.Count > 0 ? stacking[^1] : null;
        if (front == null)
        {
            Open(targets.Select(t => StateOf(t, null)).ToList(), targets.Count - 1, null, false);
        }
        else
        {
            var from = front.Context;
            var index = front.Tabs.ToList().FindIndex(t => ReferenceEquals(t.Context, from)) + 1;
            for (var i = 0; i < targets.Count; i++)
                front.Add(StateOf(targets[i], from), activate: i == targets.Count - 1, index + i);
            if (!services.Environment.IsE2E)
            {
                front.Activate();
                Features.OpenFromOutside.ForegroundWindow.Bring(front.Handle); // in front of other apps too, restored if minimised
            }
        }
        if (front == null && !services.Environment.IsE2E && stacking.Count > 0)
            Features.OpenFromOutside.ForegroundWindow.Bring(stacking[^1].Handle);
        Changed();
    }

    private async Task<IReadOnlyList<SessionWindow>> SanitizeAsync(IReadOnlyList<SessionWindow> saved)
    {
        var home = services.Environment.Home;
        IReadOnlyList<string> mounts = services.Environment.VolumesDir is { } volumes ? [volumes] : [];
        var work = Task.Run(() => (IReadOnlyList<SessionWindow>)saved.Select(window => window with
        {
            Tabs = window.Tabs.Select(tab => tab with
            {
                Panes = tab.Panes.Select(pane =>
                    SessionSanitizer.Sanitize(pane, home, mounts, p => Directory.Exists(PathUtil.ForApi(p)))).ToList(),
            }).ToList(),
        }).ToList());
        if (await Task.WhenAny(work, Task.Delay(SanitizeWait)) == work) return await work;
        services.Log.Write("session: the saved folders took too long to check");
        return saved; // a folder that is gone says so in its tab
    }

    private static IReadOnlyList<WindowFrame> Screens() =>
        Monitors.WorkAreas().Select(a => new WindowFrame(a.X, a.Y, a.Width, a.Height)).ToList();

    private TabWindow Open(IReadOnlyList<BrowserState> tabs, int selected, WindowFrame? frame, bool maximized)
    {
        var window = new TabWindow(this);
        windows.Add(window);
        stacking.Add(window);
        for (var i = 0; i < tabs.Count; i++) window.Add(tabs[i], activate: i == selected);
        if (frame != null) window.Place(frame);
        else
        {
            WindowChrome.SetDefaultSize(window.Handle, 1100, 700);
            window.NoteFrame();
        }
        // a test's window never takes the keyboard from whatever the developer is doing
        if (services.Environment.IsE2E) window.AppWindow.Show(activateWindow: false);
        else window.Activate();
        if (maximized) window.Maximize();
        window.NoteFrame();
        return window;
    }

    /// <summary>A new window on <paramref name="path"/>, cascaded from the one <paramref name="from"/> is in.</summary>
    public void OpenWindow(string path, WindowContext from)
    {
        WindowFrame? frame = null;
        var screens = Screens();
        if (from.Host is { } source && screens.Count > 0)
        {
            var scale = Monitors.Scale(source.Handle);
            var screen = WindowPlacement.ReachableScreen(source.Frame, screens) ?? screens[0];
            frame = WindowPlacement.NewWindow(source.Frame, screen, 1100 * scale, 700 * scale);
        }
        Open([StateFor(path, from)], 0, frame, false);
        Changed();
    }

    /// <summary>A tab dragged out of the strip: a window of its own where it was let go, with everything it had.</summary>
    internal void TearOut(TabWindow source, BrowserTab tab)
    {
        if (source.Tabs.Count < 2 || !source.Tabs.Contains(tab)) return;
        var state = tab.Context.Model.State;
        var (x, y) = Monitors.Pointer();
        var frame = WindowPlacement.Place(source.Frame with { X = x - 120, Y = y - 16 }, Screens());
        source.DropTab(tab.Context);
        Open([state], 0, frame, false);
        Changed();
    }

    // MARK: following the windows

    internal void CameForward(TabWindow window)
    {
        if (stacking.Count == 0 || stacking[^1] == window || !stacking.Remove(window)) return;
        stacking.Add(window);
        Changed();
    }

    internal void Closed(TabWindow window)
    {
        // closing the last window keeps the session as it was just before: the next launch brings it back with all its tabs
        if (windows.Count == 1) SaveNow(stop: true);
        windows.Remove(window);
        stacking.Remove(window);
        window.DisposeAll();
        if (windows.Count == 0) Features.Settings.SettingsWindowHost.CloseIfOpen(); // the app ends with its last browser window
        Changed();
    }

    /// <summary>File ▸ Exit: one question about every busy terminal, then <see cref="Exit"/>.</summary>
    public async Task ExitAsync()
    {
        var busy = windows.SelectMany(w => w.BusyTerminals()).ToList();
        if (busy.Count > 0 && stacking.Count > 0 && !await TerminalCloseGuard.AllowAsync(stacking[^1].Context, busy)) return;
        Exit();
    }

    /// <summary>Closes every window; all of them come back next time.</summary>
    public void Exit()
    {
        Features.OpenFromOutside.SingleInstance.BeginClosing(); // a launch that arrives from now on is told "closing" and waits for the place
        SaveNow(stop: true);
        TerminalService.For(services).EndAll();
        foreach (var window in windows.ToList()) window.Close();
    }

    // MARK: writing the session

    /// <summary>Something the session holds changed: write it shortly.</summary>
    public void Changed()
    {
        if (!recording || windows.Count == 0) return;
        if (timer == null)
        {
            timer = windows[0].DispatcherQueue.CreateTimer();
            timer.Interval = SaveDelay;
            timer.IsRepeating = false;
            timer.Tick += (_, _) =>
            {
                if (!recording || windows.Count == 0) return;
                var snapshot = Snapshot();
                var number = ++generation;
                _ = Task.Run(() => file.Write(snapshot, number));
            };
        }
        if (!timer.IsRunning) timer.Start();
    }

    private SessionSnapshot Snapshot() => new(stacking.Select(w => w.Snapshot()).ToList());

    private void SaveNow(bool stop)
    {
        if (!recording || windows.Count == 0) return;
        if (stop)
        {
            recording = false;
            timer?.Stop();
        }
        file.Write(Snapshot(), ++generation);
    }
}
