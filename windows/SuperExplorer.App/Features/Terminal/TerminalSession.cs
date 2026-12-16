using System.ComponentModel;
using System.Security.Cryptography;
using System.Text;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.Terminal;

/// <summary>
/// One terminal pane's shell: the pseudo console, what it printed (kept so a new view can draw it again), and what is known about
/// it. The output is handed to the view a piece at a time; while the view is far behind, the reader waits, and so does the program.
/// </summary>
internal sealed class TerminalSession
{
    private const int HistoryBytes = 1_000_000;
    private const int MaxPending = 2_000_000;

    private readonly TerminalService service;
    private readonly object gate = new();
    private readonly List<byte[]> pending = [];
    private int pendingBytes, unacknowledged;
    private bool flushQueued;
    private readonly List<byte[]> history = [];
    private int historyBytes;
    private PseudoConsoleSession? console;
    private readonly string secret = Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
    private DateTime startedAt;
    private bool ended;

    public PaneId Pane { get; }
    public string Folder { get; private set; }
    public ShellKind Kind { get; }
    public string? Distro { get; }
    public TerminalStatus Status { get; } = new();
    public TerminalFollow Follow { get; }
    public TerminalView? View { get; private set; }
    /// <summary>The line that was entered last, for the question before closing.</summary>
    public string Command { get; set; } = "";
    public string Screen { get; set; } = "";
    public string Selection { get; set; } = "";
    public int Columns { get; private set; } = 80;
    public int Rows { get; private set; } = 25;
    public int ProcessId => console?.ProcessId ?? 0;
    public bool Running => console != null && !ended && !HasExited;
    public bool HasExited { get; private set; }
    private readonly TerminalSettings settings;

    public TerminalSession(TerminalService service, PaneId pane, string folder, TerminalSettings settings)
    {
        this.service = service;
        this.settings = settings;
        Pane = pane;
        Folder = folder;
        Kind = settings.Shell;
        Distro = settings.Distro;
        Follow = new TerminalFollow(folder);
    }

    /// <summary>Would closing it lose something?</summary>
    public bool Busy => Running && Status.IsBusy(console!.ProcessIds().Count(id => id != console.ProcessId));

    public void Attach(TerminalView view)
    {
        if (ReferenceEquals(View, view)) return;
        View?.Close();
        View = view;
        lock (gate)
        {
            unacknowledged = 0;
            pending.Clear(); // the history has it all
            pendingBytes = 0;
            Monitor.PulseAll(gate);
        }
    }

    public void Detach(WindowContext window)
    {
        if (View == null || !ReferenceEquals(View.Window, window)) return;
        View.Close();
        View = null;
        lock (gate) Monitor.PulseAll(gate);
    }

    /// <summary>The view is ready, at this size: the shell is started, or what it printed so far is drawn again.</summary>
    public void Ready(int columns, int rows)
    {
        (Columns, Rows) = (columns, rows);
        if (console == null && !ended) Start();
        else
        {
            byte[] all;
            lock (gate)
            {
                all = history.SelectMany(b => b).ToArray();
                pending.Clear();
                pendingBytes = 0;
            }
            View?.Replay(all);
            console?.Resize(columns, rows);
        }
    }

    public void Resize(int columns, int rows)
    {
        (Columns, Rows) = (columns, rows);
        console?.Resize(columns, rows);
    }

    private void Start()
    {
        var environment = service.Services.Environment;
        var folder = Folder;
        while (!Directory.Exists(PathUtil.ForApi(folder)) && !PathUtil.IsRoot(folder)) folder = PathUtil.Parent(folder);
        try
        {
            var start = ShellLaunch.Start(settings, TerminalPrograms.Find(environment), folder, environment.Home, secret,
                System.Environment.GetEnvironmentVariable("PROMPT"));
            console = PseudoConsoleSession.Start(start.CommandLine, start.WorkingDirectory, start.Environment, ["SE_"], Columns, Rows);
        }
        catch (Exception error) when (error is Win32Exception or IOException or UnauthorizedAccessException)
        {
            service.Services.Log.Write($"terminal: {error.Message}");
            HasExited = true;
            Print($"The shell could not be started: {error.Message}\r\n");
            return;
        }
        startedAt = DateTime.UtcNow;
        service.Services.Log.Write($"terminal: started {Kind} as process {console.ProcessId}");
        console.Output += OnOutput;
        console.Exited += code => service.Queue.TryEnqueue(() => OnExited(code));
        console.Begin();
    }

    private void Print(string text) => OnOutput(Encoding.UTF8.GetBytes(text));

    private void OnExited(int code)
    {
        if (ended) return;
        HasExited = true;
        // a shell that could not even start (a missing distribution) stays to say why
        if (code != 0 && DateTime.UtcNow - startedAt < TimeSpan.FromSeconds(2) && !Status.UserActed)
            Print($"\r\n[Process completed with code {code}]\r\n");
        else service.Closed(this);
    }

    // MARK: output

    private void OnOutput(byte[] data)
    {
        lock (gate)
        {
            // hold the program back while the view is far behind (never with no view to catch up)
            while (!ended && View != null && pendingBytes + unacknowledged > MaxPending && !service.Queue.HasThreadAccess)
                if (!Monitor.Wait(gate, 1000)) break;
            history.Add(data);
            historyBytes += data.Length;
            while (historyBytes > HistoryBytes && history.Count > 1)
            {
                historyBytes -= history[0].Length;
                history.RemoveAt(0);
            }
            pending.Add(data);
            pendingBytes += data.Length;
            if (flushQueued) return;
            flushQueued = true;
        }
        if (!service.Queue.TryEnqueue(Flush))
            lock (gate) flushQueued = false;
    }

    private void Flush()
    {
        byte[] all;
        lock (gate)
        {
            flushQueued = false;
            if (View is not { IsReady: true }) return; // it asks for the history when it is ready
            if (pending.Count == 0) return;
            all = pending.SelectMany(b => b).ToArray();
            pending.Clear();
            pendingBytes = 0;
            unacknowledged += all.Length;
        }
        View.Write(all);
    }

    public void Acknowledge(int bytes)
    {
        lock (gate)
        {
            unacknowledged = Math.Max(0, unacknowledged - bytes);
            Monitor.PulseAll(gate);
        }
    }

    // MARK: input

    /// <summary>Keys from the view, a paste, dropped paths.</summary>
    public void Input(string data)
    {
        if (ended || HasExited) return;
        Status.Input(data);
        console?.Write(Encoding.UTF8.GetBytes(data));
    }

    /// <summary>
    /// The view dropped its buffer. The pseudo console keeps a screen of its own and would draw over the view from the old
    /// row, so a shell at its prompt is asked to clear that too: Ctrl+L (PowerShell's and bash's line editors keep what is
    /// typed), and for cmd, which has no such key, <c>cls</c> at an empty line only.
    /// </summary>
    public void Cleared()
    {
        if (ended || HasExited || !Status.AtPrompt) return;
        if (Kind != ShellKind.Cmd) console?.Write("\f"u8.ToArray());
        else if (Status.CanType)
        {
            Status.Input("cls\r", byUser: false);
            console?.Write("cls\r"u8.ToArray());
        }
    }

    /// <summary>The shell said it is at a prompt, in <paramref name="payload"/>'s folder.</summary>
    public void Mark(string payload)
    {
        if (ShellLaunch.PromptFolder(payload, secret, Kind, Distro) is not { } folder) return;
        Status.Prompt();
        Command = "";
        if (folder.Length == 0) return;
        Folder = PathUtil.Normalize(folder);
        service.ShellAt(this, Folder);
    }

    /// <summary>Follow folder: types the change of folder, only at an empty prompt. A move that cannot be told now is dropped.</summary>
    public void ChangeFolder(string folder)
    {
        if (ended || HasExited) return;
        if (Follow.Requested != null)
        {
            Follow.AskLater(folder);
            return;
        }
        var busy = Kind != ShellKind.Wsl && console?.ProcessIds().Any(id => id != console.ProcessId) == true && !Status.AtPrompt;
        if (!Status.CanType || busy || TerminalText.ChangeDirectory(Kind, folder) is not { } line)
        {
            Follow.Refused();
            return;
        }
        Follow.Asked(folder);
        Status.Input(line, byUser: false);
        console?.Write(Encoding.UTF8.GetBytes(line));
    }

    public void End()
    {
        if (ended) return;
        ended = true;
        lock (gate) Monitor.PulseAll(gate);
        console?.Dispose();
        View?.Close();
        View = null;
    }
}

/// <summary>Where the shells are on this PC.</summary>
internal static class TerminalPrograms
{
    public static ShellPrograms Find(AppEnvironment environment)
    {
        var system = System.Environment.GetFolderPath(System.Environment.SpecialFolder.System);
        var seven = Path.Combine(System.Environment.GetFolderPath(System.Environment.SpecialFolder.ProgramFiles), @"PowerShell\7\pwsh.exe");
        var rc = Path.Combine(environment.UserData, "terminal", "bashrc");
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(rc)!);
            File.WriteAllText(rc, ShellLaunch.BashRc);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return new ShellPrograms(
            File.Exists(seven) && !environment.IsE2E ? seven : Path.Combine(system, @"WindowsPowerShell\v1.0\powershell.exe"),
            Path.Combine(system, "cmd.exe"), Path.Combine(system, "wsl.exe"), rc)
        {
            // a test never runs the developer's profile scripts
            NoProfile = environment.IsE2E,
            Profile = environment.IsE2E ? System.Environment.GetEnvironmentVariable("SE_TERMINAL_PROFILE") : null,
        };
    }
}
