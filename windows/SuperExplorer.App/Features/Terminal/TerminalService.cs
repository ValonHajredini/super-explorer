using System.ComponentModel;
using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Terminal;

/// <summary>
/// The shells of the whole app, one for each terminal pane, by pane id: they live outside the views (a layout change or a tab
/// dragged out makes new ones) and end when no window has their pane any more. It also keeps each shell and its file pane in the
/// same folder. All on the UI thread; only the pseudo console's output arrives on another.
/// </summary>
internal sealed class TerminalService
{
    private static readonly ConditionalWeakTable<AppServices, TerminalService> All = [];

    private readonly AppServices services;
    private readonly Dictionary<PaneId, TerminalSession> sessions = [];
    private readonly List<WindowContext> windows = [];
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private bool sweepQueued, followQueued;
    private TerminalSettings? settings;

    private TerminalService(AppServices services) => this.services = services;

    public static TerminalService For(AppServices services) => All.GetValue(services, s => new TerminalService(s));

    public AppServices Services => services;
    public DispatcherQueue Queue => queue;
    public IReadOnlyCollection<TerminalSession> Sessions => sessions.Values;

    private string SettingsPath => SettingsFile.PathFor(services.Environment.UserData, "terminal");

    public TerminalSettings Settings
    {
        get => settings ??= TerminalSettings.FromJson(SettingsFile.Read(SettingsPath));
        set
        {
            settings = value;
            SettingsFile.Write(SettingsPath, value.ToJson());
            foreach (var window in windows) window.RaiseCommandStateChanged();
        }
    }

    /// <summary>A tab: its panes are watched while it lives.</summary>
    public void Register(WindowContext window)
    {
        windows.Add(window);
        void Changed()
        {
            Sweep();
            Follow();
        }
        void Pane(PaneId _) => Changed();
        window.Model.PaneChanged += Pane;
        window.Model.ActivePaneChanged += Pane;
        window.Model.LayoutChanged += Changed;
        window.WhenClosed(() =>
        {
            window.Model.PaneChanged -= Pane;
            window.Model.ActivePaneChanged -= Pane;
            window.Model.LayoutChanged -= Changed;
            windows.Remove(window);
            foreach (var session in sessions.Values) session.Detach(window);
            // a tab dragged out is made again at once, in the same turn: only then is a pane known to be gone
            Sweep();
        });
    }

    public TerminalSession? Find(PaneId pane) => sessions.GetValueOrDefault(pane);

    public TerminalSession For(PaneId pane, string folder)
    {
        if (sessions.TryGetValue(pane, out var found)) return found;
        var made = sessions[pane] = new TerminalSession(this, pane, folder, Settings);
        Follow();
        return made;
    }

    /// <summary>The window that has this terminal pane.</summary>
    public WindowContext? Owner(PaneId pane) =>
        windows.FirstOrDefault(w => !w.IsClosed && w.Model.State.Pane(pane) is { ListsFolder: false });

    private void Sweep()
    {
        if (sweepQueued || sessions.Count == 0) return;
        sweepQueued = queue.TryEnqueue(DispatcherQueuePriority.Low, () =>
        {
            sweepQueued = false;
            foreach (var (pane, session) in sessions.ToList())
                if (Owner(pane) == null)
                {
                    sessions.Remove(pane);
                    session.End();
                }
        });
    }

    /// <summary>Ends every shell; the app is going.</summary>
    public void EndAll()
    {
        foreach (var session in sessions.Values.ToList()) session.End();
        sessions.Clear();
    }

    // MARK: following

    private void Follow()
    {
        if (followQueued || sessions.Count == 0) return;
        followQueued = queue.TryEnqueue(() =>
        {
            followQueued = false;
            foreach (var session in sessions.Values.ToList()) FollowPane(session);
        });
    }

    /// <summary>The file pane this terminal follows, in the window that has it.</summary>
    public PaneState? Followed(TerminalSession session)
    {
        if (Owner(session.Pane) is not { } window || window.Model.State.TabContaining(session.Pane) is not { } tab) return null;
        return tab.FollowTarget(session.Pane) is { } target ? window.Model.State.Pane(target) : null;
    }

    private void FollowPane(TerminalSession session)
    {
        var target = Followed(session);
        if (session.Follow.PaneShows(target?.Id, target?.Path, Settings.Follow) is { } folder) session.ChangeFolder(folder);
    }

    /// <summary>The shell says where it is: the header follows, and the file pane when the user moved the shell.</summary>
    public void ShellAt(TerminalSession session, string folder)
    {
        if (Owner(session.Pane) is not { } window) return;
        var target = Followed(session);
        var move = session.Follow.ShellMoved(folder, target?.Path, Settings.Follow, session.Status.UserActed);
        window.Model.SetTerminalFolder(session.Pane, folder);
        if (move && target != null && !target.HasOverlay) _ = window.Model.NavigateAsync(target.Id, folder);
        if (session.Follow.TakePending() is { } pending) session.ChangeFolder(pending);
    }

    /// <summary>The shell ended by itself.</summary>
    public void Closed(TerminalSession session)
    {
        Owner(session.Pane)?.Model.CloseTerminal(session.Pane);
        Owner(session.Pane)?.FocusActivePane?.Invoke();
    }
}
