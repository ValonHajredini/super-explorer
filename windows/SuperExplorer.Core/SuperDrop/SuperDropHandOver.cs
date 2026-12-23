using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

// w_56 (NB3b, rule book §16.8 and §22.6): receive files while Super Explorer is closed. Two processes of the same executable share one identity and one
// network name: the app, and the tray helper (`SuperExplorer.exe --superdrop-helper`). Only one of them announces this PC at a time; the one that is not
// must be out of the way within about a second. They agree through three lock files in `<user data>\superdrop\`, each held open with no sharing: Windows
// drops a handle when its process ends, however it ends, so a crashed app or helper never leaves the other waiting for a flag nobody will clear.
// Pure: no file, no process, no registry, no clock. The Shell and the app hold the real things.

/// <summary>What the helper does at each look (about twice a second), and what the app does around it.</summary>
public static class SuperDropHandOverRules
{
    /// <summary>How often the helper looks at the app's lock and the switch.</summary>
    public const double PollSeconds = 0.5;
    /// <summary>How long the app waits for the helper to leave the network before it announces anyway.</summary>
    public const double AppWaitSeconds = 3.0;
    /// <summary>The helper's own check that it still is the build that is on disk (after an update replaced it).</summary>
    public const double BundleCheckSeconds = 5.0;

    public enum Role
    {
        /// <summary>Announces and takes new questions.</summary>
        Active,
        /// <summary>The app is running: the helper stays out of the way (finishing what it was already doing).</summary>
        Idle,
        /// <summary>The switch is off, or this build was replaced: leave.</summary>
        Quit,
    }

    public static Role RoleFor(bool switchOn, bool appRunning, bool buildIsCurrent = true) =>
        !switchOn || !buildIsCurrent ? Role.Quit : appRunning ? Role.Idle : Role.Active;

    /// <summary>The app, at launch: may it announce, or must it wait for the helper to go quiet first?</summary>
    public static bool AppMustWait(bool helperAnnouncing, double waitedSeconds) => helperAnnouncing && waitedSeconds < AppWaitSeconds;

    /// <summary>The helper that is going quiet: the transport and listener first, the lock after (a shared-folder record is named by the ID, so two writers would clobber each other).</summary>
    public enum QuietStep { StopAdvertising, StopListening, ReleaseAnnouncingLock }

    public static readonly IReadOnlyList<QuietStep> GoingQuiet = [QuietStep.StopAdvertising, QuietStep.StopListening, QuietStep.ReleaseAnnouncingLock];

    /// <summary>The helper's build is current while the build on disk has the same version; a missing file is not current.</summary>
    public static bool BuildIsCurrent(string running, string? onDisk) => onDisk == running;

    /// <summary>An update put ANOTHER build at the helper's path (not "nothing there yet", which is the moment between the old one going away and the new one arriving).</summary>
    public static bool ReplacedByNewer(bool buildIsCurrent, string? onDisk) => !buildIsCurrent && !string.IsNullOrEmpty(onDisk);
}

/// <summary>
/// The one switch of NB3b: "Receive files when Super Explorer is closed". Off by default; a damaged file or a wrong type never turns it on. <see cref="LineDismissed"/> is the
/// map's one dismissible line about it (§22.1), which lives beside the switch.
/// </summary>
public sealed record SuperDropBackgroundSettings(bool ReceiveWhenClosed = false, bool LineDismissed = false)
{
    /// <summary>The document's name (<c>settings\superdrop-background.json</c>). The app writes it, on and off; the helper only ever writes <c>receiveWhenClosed: false</c> ("Turn off" in its menu).</summary>
    public const string Name = "superdrop-background";

    public static SuperDropBackgroundSettings FromJson(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new();
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return new();
            bool Flag(string name) => root.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.True;
            return new(Flag("receiveWhenClosed"), Flag("lineDismissed"));
        }
        catch (JsonException) { return new(); }
    }

    public string ToJson() => JsonSerializer.Serialize(new { receiveWhenClosed = ReceiveWhenClosed, lineDismissed = LineDismissed });

    public static SuperDropBackgroundSettings Read(ISuperDropJsonFiles files) => FromJson(files.Read(Name));
}

/// <summary>The helper's value in the current user's Run key: what it is called, what it runs, and what the app does about a stale one.</summary>
public static class SuperDropHelperRun
{
    /// <summary>The command-line argument that makes <c>SuperExplorer.exe</c> the tray helper.</summary>
    public const string Argument = "--superdrop-helper";
    /// <summary>The value's own name (not the app's "Start at sign-in" value).</summary>
    public const string ValueName = "Super Explorer Super Drop";

    /// <summary>The command the value holds: the quoted executable and the argument.</summary>
    public static string Command(string exePath) => "\"" + exePath.Replace("\"", "") + "\" " + Argument;

    public enum Action { None, Write, Remove }

    /// <summary>
    /// What to do to the value so it is what the switch says. Switch off: none must be left. On: the value is there and runs THIS executable (an app that was
    /// updated or moved replaces a stale value; paths compare as Windows does, ignoring case).
    /// </summary>
    public static Action Plan(bool switchOn, string? current, string expectedCommand)
    {
        if (!switchOn) return string.IsNullOrEmpty(current) ? Action.None : Action.Remove;
        return string.Equals(current?.Trim(), expectedCommand, StringComparison.OrdinalIgnoreCase) ? Action.None : Action.Write;
    }

    /// <summary>The app, at launch: the helper is started only when the person turned it on, the value is there and no helper runs (a sign-in starts it by itself).</summary>
    public static bool StartAtLaunch(bool switchOn, bool valueIsThere, bool helperRunning) => switchOn && valueIsThere && !helperRunning;

    /// <summary>The app, at quit: the helper takes over only while the switch is on.</summary>
    public static bool StartAtQuit(bool switchOn, bool helperRunning) => switchOn && !helperRunning;
}

/// <summary>The names the app and the helper share, all derived from the user data folder, so two test copies never meet.</summary>
public static class SuperDropHandOverNames
{
    public const string AppLock = "app.lock", AnnouncingLock = "announcing.lock", HelperLock = "helper.lock";

    /// <summary>16 hex characters of the SHA-256 of the lower-cased, normalised folder: a stable name for a mutex or an event.</summary>
    public static string Key(string userData)
    {
        var text = PathUtil.Normalize(userData).ToLowerInvariant();
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)))[..16].ToLowerInvariant();
    }

    /// <summary>One helper per user data folder (a second one leaves at once).</summary>
    public static string HelperMutex(string userData) => "Local\\SuperExplorer.SuperDrop.Helper." + Key(userData);

    /// <summary>"Look now": the app posts it when it opens, quits or the switch changes; a hint only, the helper always decides from the locks and the file.</summary>
    public static string Signal(string userData) => "Local\\SuperExplorer.SuperDrop.Signal." + Key(userData);

    /// <summary>The marker the helper's "Super Drop settings…" leaves for the app.</summary>
    public const string OpenSettingsMarker = "open-settings";
}

/// <summary>One line of the helper's tray menu.</summary>
public sealed record SuperDropTrayLine(string Id, string Text, SuperDropTrayLineKind Kind = SuperDropTrayLineKind.Item, bool Enabled = true);

public enum SuperDropTrayLineKind { Item, Header, Separator }

/// <summary>A question that waits, as the tray menu needs it (the helper turns an incoming transfer into this).</summary>
public sealed record SuperDropTrayQuestion(string TransferId, string Sender, string What, string? Code = null);

/// <summary>The tray's menu and tooltip: pure, so what the person is shown is tested without a window.</summary>
public static class SuperDropTrayMenu
{
    public const string OpenApp = "open-app", OpenSettings = "open-settings", TurnOff = "turn-off";
    public const int MaxQuestions = 8;

    public static string AcceptId(string transferId) => "accept:" + transferId;
    public static string DeclineId(string transferId) => "decline:" + transferId;

    /// <summary>The questions at the top (each its header, Accept and Decline), then the three lines that are always there.</summary>
    public static IReadOnlyList<SuperDropTrayLine> Build(IReadOnlyList<SuperDropTrayQuestion> questions, string? problem = null)
    {
        var lines = new List<SuperDropTrayLine>();
        foreach (var q in questions.Take(MaxQuestions))
        {
            lines.Add(new($"question:{q.TransferId}", SuperDropNotificationText.OneLine($"“{q.Sender}” wants to send you {q.What}" + (q.Code is null ? "" : "  ·  Code " + q.Code), 100), SuperDropTrayLineKind.Header, false));
            lines.Add(new(AcceptId(q.TransferId), "Accept"));
            lines.Add(new(DeclineId(q.TransferId), "Decline"));
            lines.Add(new($"separator:{q.TransferId}", "", SuperDropTrayLineKind.Separator));
        }
        if (questions.Count > MaxQuestions) lines.Add(new("more", $"and {questions.Count - MaxQuestions} more — open Super Explorer", SuperDropTrayLineKind.Header, false));
        if (problem is { Length: > 0 }) lines.Add(new("problem", SuperDropNotificationText.OneLine(problem, 100), SuperDropTrayLineKind.Header, false));
        lines.Add(new(OpenApp, "Open Super Explorer"));
        lines.Add(new(OpenSettings, "Super Drop settings…"));
        lines.Add(new("separator:end", "", SuperDropTrayLineKind.Separator));
        lines.Add(new(TurnOff, "Turn off"));
        return lines;
    }

    /// <summary>The icon's tooltip; the icon carries a dot while <paramref name="questions"/> is above zero.</summary>
    public static string Tooltip(int questions) => questions switch
    {
        0 => "Super Drop — receiving files while Super Explorer is closed",
        1 => "Super Drop — 1 question is waiting",
        _ => $"Super Drop — {questions} questions are waiting",
    };
}
