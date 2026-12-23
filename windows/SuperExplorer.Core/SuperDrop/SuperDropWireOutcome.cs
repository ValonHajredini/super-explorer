using System.Globalization;

namespace SuperExplorer.Core.SuperDrop;

public enum SuperDropWireOutcomeKind
{
    /// <summary>Sender: the other computer has it and says so. Receiver: it is saved.</summary>
    Done,
    /// <summary>The person on the receiving computer pressed Decline.</summary>
    Declined,
    /// <summary>The receiving computer has no room.</summary>
    NoSpace,
    /// <summary>A file of the transfer is bigger than the receiving volume can hold (<see cref="SuperDropWireOutcome.Max"/>: how big a file may be there, if it said).</summary>
    TooLarge,
    /// <summary>The receiving computer had too many questions or connections open.</summary>
    Busy,
    /// <summary>NB7 (§14.7), sender: the receiving computer is not taking more questions from this one right now: try again in <see cref="SuperDropWireOutcome.WaitSeconds"/>.</summary>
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
    /// <summary>The other side said it failed (<c>error</c> with a code: <see cref="SuperDropWireOutcome.PeerCode"/>).</summary>
    PeerError,
    ConnectionLost,
    TimedOut,
    /// <summary>This computer could not read or write the file.</summary>
    Disk,
    /// <summary>The key the other side showed is not the ID that was picked.</summary>
    WrongComputer,
}

/// <summary>How a transfer ended, for either side. The words, the test state and the log all come from this.</summary>
public sealed record SuperDropWireOutcome(SuperDropWireOutcomeKind Kind)
{
    public long? Max { get; init; }
    public int WaitSeconds { get; init; }
    public SuperDropFailureKind? Failure { get; init; }
    /// <summary>The <c>code</c> of the other side's <c>error</c>.</summary>
    public string? PeerCode { get; init; }

    public static readonly SuperDropWireOutcome Done = new(SuperDropWireOutcomeKind.Done);
    public static readonly SuperDropWireOutcome Declined = new(SuperDropWireOutcomeKind.Declined);
    public static readonly SuperDropWireOutcome NoSpace = new(SuperDropWireOutcomeKind.NoSpace);
    public static readonly SuperDropWireOutcome Busy = new(SuperDropWireOutcomeKind.Busy);
    public static readonly SuperDropWireOutcome PairingOnly = new(SuperDropWireOutcomeKind.PairingOnly);
    public static readonly SuperDropWireOutcome NoAnswer = new(SuperDropWireOutcomeKind.NoAnswer);
    public static readonly SuperDropWireOutcome SenderGaveUp = new(SuperDropWireOutcomeKind.SenderGaveUp);
    public static readonly SuperDropWireOutcome CancelledByUser = new(SuperDropWireOutcomeKind.CancelledByUser);
    public static readonly SuperDropWireOutcome CancelledByPeer = new(SuperDropWireOutcomeKind.CancelledByPeer);
    public static readonly SuperDropWireOutcome Paused = new(SuperDropWireOutcomeKind.Paused);
    public static readonly SuperDropWireOutcome PeerForgot = new(SuperDropWireOutcomeKind.PeerForgot);
    public static readonly SuperDropWireOutcome NotOurs = new(SuperDropWireOutcomeKind.NotOurs);
    public static SuperDropWireOutcome TooLarge(long? max) => new(SuperDropWireOutcomeKind.TooLarge) { Max = max };
    public static SuperDropWireOutcome Limited(int waitSeconds) => new(SuperDropWireOutcomeKind.Limited) { WaitSeconds = waitSeconds };
    public static SuperDropWireOutcome Fail(SuperDropFailureKind failure, string? peerCode = null) => new(SuperDropWireOutcomeKind.Failed) { Failure = failure, PeerCode = peerCode };

    public static readonly SuperDropWireOutcome FailedProtocol = Fail(SuperDropFailureKind.ProtocolViolation);
}

/// <summary>What each side tells its person (§9.4), with "PC" where the Mac's words say "Mac". The names are the other computer's text and the caller has cleaned them.</summary>
public static class SuperDropWireOutcomeText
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
    public static string ForSender(SuperDropWireOutcome outcome, string computer, long size = 0, string file = "") => outcome.Kind switch
    {
        SuperDropWireOutcomeKind.Done => "Sent",
        SuperDropWireOutcomeKind.Declined => "Declined",
        SuperDropWireOutcomeKind.NoAnswer => "No answer",
        SuperDropWireOutcomeKind.NoSpace => $"Not enough space on {computer} for {Formatting.FormatSize(size)}",
        SuperDropWireOutcomeKind.TooLarge => outcome.Max is { } max ? $"{computer} can’t store files over {BinarySize(max)}" : $"{computer} can’t store a file this big",
        SuperDropWireOutcomeKind.Busy => $"{computer} is busy. Try again in a moment.",
        SuperDropWireOutcomeKind.Limited => Limited(computer, outcome.WaitSeconds),
        SuperDropWireOutcomeKind.CancelledByUser => "Cancelled",
        SuperDropWireOutcomeKind.CancelledByPeer or SuperDropWireOutcomeKind.SenderGaveUp or SuperDropWireOutcomeKind.PeerForgot => $"Cancelled by {computer}",
        SuperDropWireOutcomeKind.Failed => Failure(outcome, computer, file),
        _ => "",
    };

    /// <summary>The sentence the receiver's row shows. <paramref name="sender"/>: the sending computer's name.</summary>
    public static string ForReceiver(SuperDropWireOutcome outcome, string sender, string file = "") => outcome.Kind switch
    {
        SuperDropWireOutcomeKind.Done => "Saved",
        SuperDropWireOutcomeKind.Declined => "Declined",
        SuperDropWireOutcomeKind.NoAnswer => "No answer",
        SuperDropWireOutcomeKind.NoSpace => "There isn’t enough space on this PC.",
        SuperDropWireOutcomeKind.TooLarge => "A file is bigger than this PC’s disk can hold.",
        SuperDropWireOutcomeKind.CancelledByUser => "Cancelled",
        SuperDropWireOutcomeKind.Busy or SuperDropWireOutcomeKind.Limited or SuperDropWireOutcomeKind.PairingOnly or SuperDropWireOutcomeKind.SenderGaveUp
            or SuperDropWireOutcomeKind.CancelledByPeer or SuperDropWireOutcomeKind.PeerForgot => $"Cancelled by {sender}",
        SuperDropWireOutcomeKind.Failed => Failure(outcome, sender, file),
        _ => "",
    };

    public static string Failure(SuperDropWireOutcome outcome, string computer, string file = "") => outcome.Failure switch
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
