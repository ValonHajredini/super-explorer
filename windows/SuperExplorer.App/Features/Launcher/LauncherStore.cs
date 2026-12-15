using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.CompilerServices;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Launcher;

/// <summary>What a launch was (a real one starts the program; under e2e it is only written down here).</summary>
internal sealed record LaunchRecord(string Folder, string? App, string? Command, string Program, IReadOnlyList<string> Arguments, string WorkingDirectory);

/// <summary>
/// The launcher's sets for the whole app (every window and tab shows the same ones): read from <c>settings\launcher.json</c>, written at
/// every change, and the default set, found once off the UI thread. All members on the UI thread.
/// </summary>
internal sealed class LauncherStore
{
    private static readonly ConditionalWeakTable<AppServices, LauncherStore> Stores = [];
    public static LauncherStore For(AppServices services) => Stores.GetValue(services, s => new LauncherStore(s));

    private readonly AppServices services;
    private readonly string file;
    private bool detecting;

    private LauncherStore(AppServices services)
    {
        this.services = services;
        file = SettingsFile.PathFor(services.Environment.UserData, LauncherSettings.FileName);
        Settings = LauncherSettings.FromJson(SettingsFile.Read(file));
        services.FollowMoves.Register("launcher", onMoves: (moves, _) => Followed(moves));
    }

    /// <summary>A folder that holds a set (or a folder above one) was renamed or moved: the set follows it.</summary>
    private void Followed(IReadOnlyList<PathMove> moves)
    {
        var next = Settings.Rebase(moves);
        if (ReferenceEquals(next, Settings)) return;
        Settings = next;
        Writes++;
        SettingsFile.Write(file, Settings.ToJson());
        Changed?.Invoke();
    }

    public LauncherSettings Settings { get; private set; }
    /// <summary>The apps found on this PC (or the test's stand-ins), in the default set's order; empty until <see cref="Detected"/>.</summary>
    public IReadOnlyList<LauncherItem> DefaultItems { get; private set; } = [];
    public bool Detected { get; private set; }
    public int Writes { get; private set; }
    public List<LaunchRecord> Launches { get; } = [];
    /// <summary>The sets or the default set changed: every bar resolves again.</summary>
    public event Action? Changed;

    public AppServices Services => services;
    public string Home => services.Environment.Home;

    /// <summary>Looks for the installed apps once, off the UI thread, and tells the bars when it is done.</summary>
    public void EnsureDetected()
    {
        if (Detected || detecting) return;
        detecting = true;
        var queue = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        _ = Task.Run(() => LauncherApps.DefaultItems(services.Environment)).ContinueWith(task =>
        {
            queue.TryEnqueue(() =>
            {
                DefaultItems = task.IsCompletedSuccessfully ? task.Result : [];
                Detected = true;
                Changed?.Invoke();
            });
        });
    }

    public LauncherResolved Resolve(string path) => LauncherRules.Resolve(path, Settings.Sets, DefaultItems, Home);

    /// <summary>Saves the draft as the folder's set (or removes the folder's own set).</summary>
    public void Apply(LauncherDraft draft, string folder)
    {
        Settings = Settings.WithAll(draft.AppliedTo(Settings.Sets, folder));
        Writes++;
        SettingsFile.Write(file, Settings.ToJson());
        Changed?.Invoke();
    }

    /// <summary>The program and arguments an item starts on a folder; null for an app whose program is gone.</summary>
    public static LaunchPlan PlanFor(LauncherItem item, string folder)
    {
        if (item.Kind is LauncherCommandKind command) return LauncherCommand.ForCommand(LauncherApps.Shell(), command.Command, folder);
        var app = (LauncherAppKind)item.Kind;
        var style = (LauncherDefaults.Candidate(app.AppId) ?? LauncherDefaults.CandidateForProgram(app.Path))?.Style ?? LauncherStyle.FolderArgument;
        return LauncherCommand.ForApp(app.Path, style, folder);
    }

    /// <summary>Opens the folder in the item's app (or runs its command there). Under e2e nothing is started: the launch is only recorded.</summary>
    public async Task LaunchAsync(LauncherItem item, string folder, WindowContext window)
    {
        if (item.Kind is LauncherCommandKind { Command: var text } && LauncherCommand.ProblemWith(text) is { } problem)
        {
            await window.TellAsync("The command can’t be run.", LauncherCommand.Message(problem));
            return;
        }
        var plan = PlanFor(item, folder);
        var name = LauncherApps.NameOf(item);
        services.Log.Write($"launch {name} {folder}");
        Launches.Add(new LaunchRecord(folder, item.IsCommand ? null : name, (item.Kind as LauncherCommandKind)?.Command, plan.Program, plan.Arguments, plan.WorkingDirectory));
        if (services.Environment.IsE2E) return;
        var why = await Task.Run(() => Start(plan));
        if (why != null) await window.TellAsync($"“{name}” couldn’t be started.", why);
    }

    private static string? Start(LaunchPlan plan)
    {
        try
        {
            var start = new ProcessStartInfo(plan.Program) { UseShellExecute = false, WorkingDirectory = plan.WorkingDirectory };
            foreach (var argument in plan.Arguments) start.ArgumentList.Add(argument);
            using var process = Process.Start(start);
            return null;
        }
        catch (Win32Exception error) { return error.Message; }
        catch (InvalidOperationException error) { return error.Message; }
        catch (IOException error) { return error.Message; }
    }
}
