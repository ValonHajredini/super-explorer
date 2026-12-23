using System.Globalization;

namespace SuperExplorer.Core.SuperDrop;

public enum SuperDropOutcomeKind
{
    /// <summary>Sender: the other computer has it and says so. Receiver: it is saved.</summary>
    Done,
    /// <summary>The person on the receiving computer pressed Decline.</summary>
    Declined,
    /// <summary>The receiving computer has no room.</summary>
    NoSpace,
    /// <summary>A file of the transfer is bigger than the receiving volume can hold (<see cref="SuperDropOutcome.Max"/>: how big a file may be there, if it said).</summary>
    TooLarge,
    /// <summary>The receiving computer had too many questions or connections open.</summary>
    Busy,
    /// <summary>NB7 (§14.7), sender: the receiving computer is not taking more questions from this one right now: try again in <see cref="SuperDropOutcome.WaitSeconds"/>.</summary>
    Limited,
    /// <summary>A line that only paired (§14.6): its pairing ended, whatever the result; nothing was offered.</summary>
    PairingOnly,
    /// <summary>Nobody answered the question.</summary>
    NoAnswer,
    /// <summary>The sender closed the line while the question was open.</summary>
    SenderGaveUp,
    CancelledByUser,
    CancelledByPeer,
    Failed,
    /// <summary>§13.3: the line broke after the transfer was accepted: nothing is lost, it waits for the other computer. Not an ending: the session keeps what it holds.</summary>
    Paused,
    /// <summary>Sender: the receiver answered <c>error unknown</c> to a resume: it has no such transfer for this computer any more (§13.4).</summary>
    PeerForgot,
    /// <summary>Receiver: a <c>resume</c> for a transfer this computer does not hold for that computer, or one that a newer line took over.</summary>
    NotOurs,
}

public enum SuperDropFailureKind
{
    /// <summary>The two apps share no protocol version.</summary>
    Version,
    /// <summary>The bytes that arrived are not what was offered (a file's size or SHA-256).</summary>
    Checksum,
    /// <summary>The other side broke the rules of the rule book (a message out of turn, bytes before accept...).</summary>
    ProtocolViolation,
    /// <summary>The other side said it failed (<c>error</c> with a code: <see cref="SuperDropOutcome.PeerCode"/>).</summary>
    PeerError,
    ConnectionLost,
    TimedOut,
    /// <summary>This computer could not read or write the file.</summary>
    Disk,
    /// <summary>The key the other side showed is not the ID that was picked.</summary>
    WrongComputer,
}

/// <summary>How a transfer ended, for either side. The words, the test state and the log all come from this.</summary>
public sealed record SuperDropOutcome(SuperDropOutcomeKind Kind)
{
    public long? Max { get; init; }
    public int WaitSeconds { get; init; }
    public SuperDropFailureKind? Failure { get; init; }
    /// <summary>The <c>code</c> of the other side's <c>error</c>.</summary>
    public string? PeerCode { get; init; }

    public static readonly SuperDropOutcome Done = new(SuperDropOutcomeKind.Done);
    public static readonly SuperDropOutcome Declined = new(SuperDropOutcomeKind.Declined);
    public static readonly SuperDropOutcome NoSpace = new(SuperDropOutcomeKind.NoSpace);
    public static readonly SuperDropOutcome Busy = new(SuperDropOutcomeKind.Busy);
    public static readonly SuperDropOutcome PairingOnly = new(SuperDropOutcomeKind.PairingOnly);
    public static readonly SuperDropOutcome NoAnswer = new(SuperDropOutcomeKind.NoAnswer);
    public static readonly SuperDropOutcome SenderGaveUp = new(SuperDropOutcomeKind.SenderGaveUp);
    public static readonly SuperDropOutcome CancelledByUser = new(SuperDropOutcomeKind.CancelledByUser);
    public static readonly SuperDropOutcome CancelledByPeer = new(SuperDropOutcomeKind.CancelledByPeer);
    public static readonly SuperDropOutcome Paused = new(SuperDropOutcomeKind.Paused);
    public static readonly SuperDropOutcome PeerForgot = new(SuperDropOutcomeKind.PeerForgot);
    public static readonly SuperDropOutcome NotOurs = new(SuperDropOutcomeKind.NotOurs);
    public static SuperDropOutcome TooLarge(long? max) => new(SuperDropOutcomeKind.TooLarge) { Max = max };
    public static SuperDropOutcome Limited(int waitSeconds) => new(SuperDropOutcomeKind.Limited) { WaitSeconds = waitSeconds };
    public static SuperDropOutcome Fail(SuperDropFailureKind failure, string? peerCode = null) => new(SuperDropOutcomeKind.Failed) { Failure = failure, PeerCode = peerCode };

    public static readonly SuperDropOutcome FailedProtocol = Fail(SuperDropFailureKind.ProtocolViolation);
}

/// <summary>What each side tells its person (§9.4), with "PC" where the Mac's words say "Mac". The names are the other computer's text and the caller has cleaned them.</summary>
public static class SuperDropOutcomeText
{
    /// <summary>1 KiB = 1024: a size limit read as people read a disk ("4 GB"): one decimal only when it is not whole.</summary>
    public static string BinarySize(long bytes)
    {
        string[] units = ["bytes", "KB", "MB", "GB", "TB", "PB"];
        double value = bytes;
        var unit = 0;
        while (value >= 1024 && unit < units.Length - 1) { value /= 1024; unit++; }
        if (unit == 0) return bytes.ToString(CultureInfo.InvariantCulture) + " bytes";
        var rounded = Math.Round(value, value >= 100 ? 0 : 1, MidpointRounding.AwayFromZero);
        return rounded.ToString("0.#", CultureInfo.InvariantCulture) + " " + units[unit];
    }

    /// <summary>The sentence the sender's row shows. <paramref name="computer"/>: the receiving computer's name; <paramref name="size"/>: the transfer's size; <paramref name="file"/>: the file the failure is about.</summary>
    public static string ForSender(SuperDropOutcome outcome, string computer, long size = 0, string file = "") => outcome.Kind switch
    {
        SuperDropOutcomeKind.Done => "Sent",
        SuperDropOutcomeKind.Declined => "Declined",
        SuperDropOutcomeKind.NoAnswer => "No answer",
        SuperDropOutcomeKind.NoSpace => $"Not enough space on {computer} for {Formatting.FormatSize(size)}",
        SuperDropOutcomeKind.TooLarge => outcome.Max is { } max ? $"{computer} can’t store files over {BinarySize(max)}" : $"{computer} can’t store a file this big",
        SuperDropOutcomeKind.Busy => $"{computer} is busy. Try again in a moment.",
        SuperDropOutcomeKind.Limited => Limited(computer, outcome.WaitSeconds),
        SuperDropOutcomeKind.CancelledByUser => "Cancelled",
        SuperDropOutcomeKind.CancelledByPeer or SuperDropOutcomeKind.SenderGaveUp or SuperDropOutcomeKind.PeerForgot => $"Cancelled by {computer}",
        SuperDropOutcomeKind.Failed => Failure(outcome, computer, file),
        _ => "",
    };

    /// <summary>The sentence the receiver's row shows. <paramref name="sender"/>: the sending computer's name.</summary>
    public static string ForReceiver(SuperDropOutcome outcome, string sender, string file = "") => outcome.Kind switch
    {
        SuperDropOutcomeKind.Done => "Saved",
        SuperDropOutcomeKind.Declined => "Declined",
        SuperDropOutcomeKind.NoAnswer => "No answer",
        SuperDropOutcomeKind.NoSpace => "There isn’t enough space on this PC.",
        SuperDropOutcomeKind.TooLarge => "A file is bigger than this PC’s disk can hold.",
        SuperDropOutcomeKind.CancelledByUser => "Cancelled",
        SuperDropOutcomeKind.Busy or SuperDropOutcomeKind.Limited or SuperDropOutcomeKind.PairingOnly or SuperDropOutcomeKind.SenderGaveUp
            or SuperDropOutcomeKind.CancelledByPeer or SuperDropOutcomeKind.PeerForgot => $"Cancelled by {sender}",
        SuperDropOutcomeKind.Failed => Failure(outcome, sender, file),
        _ => "",
    };

    public static string Failure(SuperDropOutcome outcome, string computer, string file = "") => outcome.Failure switch
    {
        SuperDropFailureKind.WrongComputer => "This is not the computer you picked.",
        SuperDropFailureKind.ConnectionLost or SuperDropFailureKind.TimedOut => $"{computer} can’t be reached.",
        SuperDropFailureKind.Checksum => $"“{file}” didn’t arrive intact.",
        SuperDropFailureKind.Disk => $"“{file}” couldn’t be read or saved.",
        SuperDropFailureKind.Version => $"{computer} and this PC don’t speak the same version of Super Drop. One of them needs an update.",
        _ => $"Something went wrong with {computer}.",
    };

    /// <summary>"OFFICE-PC isn't taking more questions from you right now. Try again in 9 minutes." (§14.7).</summary>
    public static string Limited(string computer, int waitSeconds)
    {
        var minutes = Math.Max(1, (int)Math.Ceiling(waitSeconds / 60.0));
        return $"{computer} isn’t taking more questions from you right now. Try again in {(minutes == 1 ? "1 minute" : minutes + " minutes")}.";
    }
}

/// <summary>What the receiving computer decides about space and how long things may take (§9.3, §10.3).</summary>
public static class SuperDropReceiving
{
    /// <summary>A file must leave a little behind it so the disk is not filled to the last byte by a sender.</summary>
    public const long ReserveBytes = 64L * 1024 * 1024;
    public const int AnswerSeconds = 120, IdleSeconds = 60, HelloSeconds = 10;

    /// <summary>Is there room for <paramref name="size"/> bytes when <paramref name="available"/> are free? Unknown free space: the write itself will say.</summary>
    public static bool HasRoom(long size, long? available) => available is not { } free || free - size >= ReserveBytes || size == 0;
}
