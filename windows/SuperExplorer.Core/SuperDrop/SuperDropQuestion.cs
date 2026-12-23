using System.Globalization;
using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>What the person says to a question.</summary>
public enum SuperDropAnswer { Accept, Decline }

/// <summary>Where an answer came from (the test state lists it; the rule does not care).</summary>
public enum SuperDropAnswerRoute { Notification, Card, Popover, Test, Menu, Automatic }

public enum SuperDropQuestionPhase { Open, Answered, Expired, Withdrawn }

/// <summary>
/// The life of one question: open, then exactly one of answered, expired (nobody answered in time) or withdrawn (the sender cancelled, the line broke).
/// The first thing that leaves "open" wins; everything after it is ignored: <c>Answer</c>, <c>Expire</c> and <c>Withdraw</c> return true only for the one
/// that counted, and the caller does the work (accept or decline the line) only then (§9.5, NB3).
/// </summary>
public sealed class SuperDropQuestionState
{
    private readonly object _lock = new();

    public SuperDropQuestionPhase Phase { get; private set; } = SuperDropQuestionPhase.Open;
    public SuperDropAnswer? Answered { get; private set; }
    public SuperDropAnswerRoute? Route { get; private set; }
    /// <summary>False: the file does not fit, so there is nothing to accept or decline; the card only informs.</summary>
    public bool HasRoom { get; }

    public SuperDropQuestionState(bool hasRoom = true) => HasRoom = hasRoom;

    public bool IsOpen => Phase == SuperDropQuestionPhase.Open;

    public bool Answer(SuperDropAnswer answer, SuperDropAnswerRoute route)
    {
        lock (_lock)
        {
            if (Phase != SuperDropQuestionPhase.Open || !HasRoom) return false;
            Phase = SuperDropQuestionPhase.Answered;
            Answered = answer;
            Route = route;
            return true;
        }
    }

    public bool Expire() => Leave(SuperDropQuestionPhase.Expired);
    public bool Withdraw() => Leave(SuperDropQuestionPhase.Withdrawn);

    private bool Leave(SuperDropQuestionPhase next)
    {
        lock (_lock)
        {
            if (Phase != SuperDropQuestionPhase.Open) return false;
            Phase = next;
            return true;
        }
    }
}

/// <summary>What the system says about this app's notifications, reduced to what the app does with it.</summary>
public enum SuperDropNotificationAuthorization { NotDetermined, Denied, Allowed }

public enum SuperDropNotificationLine { Allow, Denied, None }

public static class SuperDropNotificationRules
{
    /// <summary>The line under the map about notifications (never a surprise: the system's question is asked only by the button).</summary>
    public static SuperDropNotificationLine Line(SuperDropNotificationAuthorization authorization, bool dismissed)
    {
        if (dismissed) return SuperDropNotificationLine.None;
        return authorization switch
        {
            SuperDropNotificationAuthorization.NotDetermined => SuperDropNotificationLine.Allow,
            SuperDropNotificationAuthorization.Denied => SuperDropNotificationLine.Denied,
            _ => SuperDropNotificationLine.None,
        };
    }

    /// <summary>While the app is in front: show a banner unless the question is already in front of the person.</summary>
    public static bool ShowBanner(bool cardIsVisible) => !cardIsVisible;

    /// <summary>"It arrived" / "it could not be saved": a second notification only for a person who has not seen it happen.</summary>
    public static bool NotifyOutcome(bool appIsActive, bool hasWindow) => !appIsActive || !hasWindow;

    /// <summary>The badge: the number of questions that wait (none: empty; 100 or more: "99+").</summary>
    public static string Badge(int openQuestions) => openQuestions <= 0 ? "" : openQuestions > 99 ? "99+" : openQuestions.ToString(CultureInfo.InvariantCulture);
}

public static class SuperDropNotificationText
{
    /// <summary>The most characters of a computer's name in a notification.</summary>
    public const int MaxNameCharacters = 60;

    /// <summary>
    /// A name the sender chose, made safe for the one line of a notification: line breaks and tabs become one space, control characters and bidi
    /// overrides go, runs of white space become one space, at most 60 characters are kept, the cut marked with "…". Empty stays empty.
    /// </summary>
    public static string OneLine(string raw, int limit = MaxNameCharacters)
    {
        var spaced = new StringBuilder();
        foreach (var rune in raw.EnumerateRunes()) spaced.Append(Rune.IsWhiteSpace(rune) ? " " : rune.ToString());
        var cleaned = SuperDropName.Clean(spaced.ToString());
        var elements = new List<string>();
        var lastWasSpace = false;
        var enumerator = StringInfo.GetTextElementEnumerator(cleaned);
        while (enumerator.MoveNext())
        {
            var element = (string)enumerator.Current;
            var isSpace = element.EnumerateRunes().All(Rune.IsWhiteSpace);
            if (isSpace) { if (!lastWasSpace) elements.Add(" "); }
            else elements.Add(element);
            lastWasSpace = isSpace;
        }
        if (limit <= 1 || elements.Count <= limit) return string.Concat(elements);
        var cut = elements.Take(limit - 1).ToList();
        while (cut.Count > 0 && cut[^1] == " ") cut.RemoveAt(cut.Count - 1);
        return string.Concat(cut) + "…";
    }

    /// <summary>"Report.pdf · 2.4 MB"</summary>
    public static string Detail(string name, long size) => name + " · " + SuperDropSizeText.Format(size);
}

/// <summary>File sizes in the words a notification and the history use ("812 bytes", "184 KB", "2.4 MB", "1.2 GB"): decimal units, like the system's file style.</summary>
public static class SuperDropSizeText
{
    public static string Format(long bytes)
    {
        if (bytes < 0) bytes = 0;
        if (bytes < 1000) return bytes == 1 ? "1 byte" : $"{bytes} bytes";
        string[] units = ["KB", "MB", "GB", "TB", "PB"];
        double value = bytes;
        var unit = -1;
        while (value >= 1000 && unit < units.Length - 1) { value /= 1000; unit++; }
        var text = unit == 0 || value >= 10
            ? Math.Round(value, MidpointRounding.AwayFromZero).ToString("0", CultureInfo.InvariantCulture)
            : Math.Round(value, 1, MidpointRounding.AwayFromZero).ToString("0.#", CultureInfo.InvariantCulture);
        return $"{text} {units[unit]}";
    }
}

/// <summary>What a notification says about one question that waits for an answer.</summary>
public sealed record SuperDropQuestionInfo(string TransferId, string Peer, string Sender, string FileName, long Size, string What = "a file",
    string Code = "", bool Trusted = false, string Lookalike = "");

/// <summary>One line of a notification's category: what the person can press.</summary>
public sealed record SuperDropNotificationAction(string Id, string Title);

public static class SuperDropNotificationCategory
{
    public const string Question = "superdrop.question", Received = "superdrop.received", Failed = "superdrop.failed",
        Receiving = "superdrop.receiving", Wifi = "superdrop.wifi";
    public const string Accept = "accept", Decline = "decline", Show = "show", Cancel = "cancel";

    public static IReadOnlyList<SuperDropNotificationAction> Actions(string category) => category switch
    {
        Question => [new(Accept, "Accept"), new(Decline, "Decline")],
        Received => [new(Show, "Show")],
        Receiving => [new(Show, "Show"), new(Cancel, "Cancel")],
        Wifi => [new(Accept, "Join"), new(Decline, "Not Now")],
        _ => [],
    };
}

/// <summary>What is posted. No picture, no attachment, no preview of the file: the sender is not trusted yet.</summary>
public sealed record SuperDropNotificationContent(string Id, string Category, string Thread, string Title, string Body, IReadOnlyDictionary<string, string> UserInfo, bool Sound)
{
    /// <summary>"“sender” wants to send you a file": Accept / Decline.</summary>
    public static SuperDropNotificationContent Question(SuperDropQuestionInfo q) => new(
        q.TransferId, SuperDropNotificationCategory.Question, q.Peer,
        $"“{q.Sender}” wants to send you {q.What}",
        string.Join("\n", new[] { SuperDropNotificationText.Detail(q.FileName, q.Size) }.Concat(SuperDropTrustText.NotificationLines(q))),
        new Dictionary<string, string> { ["transferID"] = q.TransferId, ["peer"] = q.Peer }, true);

    /// <summary>"Report.pdf arrived from “sender”": Show. <paramref name="name"/> is the name the file was saved under (a taken name is numbered).</summary>
    public static SuperDropNotificationContent Arrived(string path, string name, string sender, string peer, string transferId, string folderName = "Downloads") => new(
        "arrived." + transferId, SuperDropNotificationCategory.Received, peer, $"{name} arrived from “{sender}”", $"Saved in {folderName}",
        new Dictionary<string, string> { ["path"] = path, ["peer"] = peer }, false);

    /// <summary>§16.7: "Receiving 3 items from “OFFICE-PC”": what "Accept without asking" says instead of a question.</summary>
    public static SuperDropNotificationContent Receiving(string sender, string peer, string transferId, string what, string detail) => new(
        "receiving." + transferId, SuperDropNotificationCategory.Receiving, peer, $"Receiving {what} from “{sender}”", detail,
        new Dictionary<string, string> { ["transferID"] = transferId, ["peer"] = peer }, false);

    /// <summary>§21.7: the question on the computer that is asked to join. Words only: the network's name and the code; no password exists on this side yet.</summary>
    public static SuperDropNotificationContent WifiShare(string id, string sharer, string peer, string ssid, string code) => new(
        id, SuperDropNotificationCategory.Wifi, peer, $"“{sharer}” wants to share the Wi-Fi “{ssid}”", $"Code {code}",
        new Dictionary<string, string> { ["transferID"] = id, ["peer"] = peer }, true);

    public static SuperDropNotificationContent NotSaved(string name, string sender, string peer, string reason, string transferId) => new(
        "failed." + transferId, SuperDropNotificationCategory.Failed, peer, $"{name} from “{sender}” could not be saved", reason,
        new Dictionary<string, string> { ["peer"] = peer }, false);

    public static SuperDropNotificationContent Cancelled(string name, string sender, string peer, string transferId) => new(
        "failed." + transferId, SuperDropNotificationCategory.Failed, peer, $"“{sender}” cancelled sending {name}", "Nothing was saved.",
        new Dictionary<string, string> { ["peer"] = peer }, false);
}
