namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// What this computer says in its hello and may use with the other (§9.2, §13.2, §14.2, §15.2). <b>Capabilities are earned</b>: the session layer sets a member only when its
/// section works completely, pings included, from the hello on. The default is none: the machines then behave as §9 alone (NB4).
/// </summary>
public sealed record SuperDropHelloCapabilities
{
    /// <summary>The protocol numbers this app speaks.</summary>
    public IReadOnlyList<int> Versions { get; init; } = [1];
    public string? AppVersion { get; init; }
    public int OldestVersion { get; init; } = 1;
    /// <summary>§13: a broken line pauses; pings run from the hello on, also while a question waits.</summary>
    public bool Resume { get; init; }
    public bool Pair { get; init; }
    /// <summary>§15: how many lines this computer takes for one transfer (1 = none extra). Said only together with <see cref="Resume"/>.</summary>
    public int Lines { get; init; } = 1;
    public SuperDropHelloSignal Signal { get; init; } = new();

    public static readonly SuperDropHelloCapabilities None = new();

    public SuperDropMessage.Hello Hello(string name, string os) => new(Versions, name, os)
    {
        AppVersion = AppVersion, OldestVersion = OldestVersion, CanResume = Resume, CanPair = Pair, Lines = Resume ? Math.Clamp(Lines, 1, 4) : 1, Signal = Signal,
    };

    /// <summary>The version both sides speak: the highest number in both lists, or null.</summary>
    public int? Choose(IReadOnlyList<int> peer) => peer.Intersect(Versions).Select(v => (int?)v).Max();
}

/// <summary>What a machine asks the session to do.</summary>
public abstract record SuperDropAction
{
    public sealed record Send(SuperDropMessage Message) : SuperDropAction;
    /// <summary>Receiver: show the question (<c>HasRoom</c> false: Accept is off). <c>Limit</c>: the question is shown because a file is over what the volume can hold (§10.3).</summary>
    public sealed record Ask(SuperDropMessage.Offer Offer, bool HasRoom, long? Limit = null) : SuperDropAction;
    /// <summary>Receiver: the person said yes and the list is complete and good: make the working tree.</summary>
    public sealed record BeginWriting(SuperDropMessage.Offer Offer) : SuperDropAction;
    /// <summary>Receiver: file entry <c>Index</c> of the list begins: open it. <c>At</c>: the byte of the file's own bytes it continues at (§13.4); 0 = from the first byte (a file that exists is made empty again).</summary>
    public sealed record OpenFile(int Index, long At = 0) : SuperDropAction;
    /// <summary>Receiver: file entry <c>Index</c> will not be taken (§13.6): remove what is held of it.</summary>
    public sealed record RemoveFile(int Index) : SuperDropAction;
    /// <summary>Receiver (§15.5): the file being written on line <c>Lane</c> was given to another line: close and forget it there; the next <c>OpenFile</c> starts it over.</summary>
    public sealed record DropOpenFile(int Lane) : SuperDropAction;
    /// <summary>Sender (resume): look at the files from list index <c>Next</c> on (size, date, identity) and answer <see cref="SuperDropSendEvent.ChangesChecked"/>.</summary>
    public sealed record CheckChanges(int Next, long At) : SuperDropAction;
    /// <summary>Receiver: file <c>Index</c> is complete; compare its SHA-256 with <c>Sha256</c> and answer <see cref="SuperDropReceiveEvent.FileChecked"/>.</summary>
    public sealed record CheckFile(int Index, string Sha256) : SuperDropAction;
    /// <summary>Receiver: every file is whole and checked: land the top-level items and answer <see cref="SuperDropReceiveEvent.Verified"/>.</summary>
    public sealed record Verify : SuperDropAction;
    /// <summary>Sender: send the list now (its parts, after the offer), then feed <see cref="SuperDropSendEvent.ListSent"/>.</summary>
    public sealed record SendList : SuperDropAction;
    /// <summary>Sender: the receiver accepted: send the files now, then <see cref="SuperDropSendEvent.AllSent"/>.</summary>
    public sealed record BeginSending : SuperDropAction;
    /// <summary>The transfer is over: close the line, remove what is half-written, tell the person.</summary>
    public sealed record Finish(SuperDropWireOutcome Outcome) : SuperDropAction;
}

public enum SuperDropReceiveEventKind
{
    Start, Received, DataReceived, Malformed, UserAccepted, UserDeclined, UserCancelled, Busy, Limited, AnswerTimeout, HelloTimeout, IdleTimeout, FileChecked, Verified, DiskFailed, ConnectionClosed,
}

/// <summary>An event of the receiving conversation. Use the factories.</summary>
public readonly record struct SuperDropReceiveEvent(SuperDropReceiveEventKind Kind, SuperDropMessage? Message = null, ulong Offset = 0, int Count = 0, bool Flag = false, int Wait = 0)
{
    public static SuperDropReceiveEvent Start => new(SuperDropReceiveEventKind.Start);
    public static SuperDropReceiveEvent Received(SuperDropMessage message) => new(SuperDropReceiveEventKind.Received, message);
    /// <summary>A data frame arrived (offset within the current file and the number of bytes).</summary>
    public static SuperDropReceiveEvent DataReceived(ulong offset, int count) => new(SuperDropReceiveEventKind.DataReceived, null, offset, count);
    /// <summary>A frame or message that is not one (§9.1, §9.2): bad length, unknown type, bad JSON, a missing field, an unknown <c>t</c>.</summary>
    public static SuperDropReceiveEvent Malformed => new(SuperDropReceiveEventKind.Malformed);
    public static SuperDropReceiveEvent UserAccepted => new(SuperDropReceiveEventKind.UserAccepted);
    public static SuperDropReceiveEvent UserDeclined => new(SuperDropReceiveEventKind.UserDeclined);
    public static SuperDropReceiveEvent UserCancelled => new(SuperDropReceiveEventKind.UserCancelled);
    /// <summary>The app has a question from this sender open already: answer <c>decline</c> with the reason <c>busy</c> (§9.3 rule 8).</summary>
    public static SuperDropReceiveEvent Busy => new(SuperDropReceiveEventKind.Busy);
    /// <summary>A stranger asked too often (§14.7): decline with <c>busy</c> and the seconds it must wait.</summary>
    public static SuperDropReceiveEvent Limited(int waitSeconds) => new(SuperDropReceiveEventKind.Limited, Wait: waitSeconds);
    public static SuperDropReceiveEvent AnswerTimeout => new(SuperDropReceiveEventKind.AnswerTimeout);
    public static SuperDropReceiveEvent HelloTimeout => new(SuperDropReceiveEventKind.HelloTimeout);
    /// <summary>The line stood still: 60 s (§9.3 rule 12) or, with §13 agreed, 15 s with no byte received (§13.2). The session judges silence from the last byte received and hands it in here.</summary>
    public static SuperDropReceiveEvent IdleTimeout => new(SuperDropReceiveEventKind.IdleTimeout);
    public static SuperDropReceiveEvent FileChecked(bool good) => new(SuperDropReceiveEventKind.FileChecked, Flag: good);
    public static SuperDropReceiveEvent Verified(bool good) => new(SuperDropReceiveEventKind.Verified, Flag: good);
    public static SuperDropReceiveEvent DiskFailed => new(SuperDropReceiveEventKind.DiskFailed);
    public static SuperDropReceiveEvent ConnectionClosed => new(SuperDropReceiveEventKind.ConnectionClosed);
}

public enum SuperDropSendEventKind
{
    Start, Received, Malformed, ListSent, AllSent, UserCancelled, AnswerTimeout, HelloTimeout, IdleTimeout, ConnectionClosed, WrongComputer, DiskFailed, ChangesChecked,
}

public readonly record struct SuperDropSendEvent(SuperDropSendEventKind Kind, SuperDropMessage? Message = null, IReadOnlyList<SuperDropSizeChange>? Changes = null)
{
    public static SuperDropSendEvent Start => new(SuperDropSendEventKind.Start);
    public static SuperDropSendEvent Received(SuperDropMessage message) => new(SuperDropSendEventKind.Received, message);
    public static SuperDropSendEvent Malformed => new(SuperDropSendEventKind.Malformed);
    /// <summary>The last <c>list</c> part has been handed to the line (§9.3 rule 4): an <c>accept</c> that comes earlier is a violation. Feed it right after queuing the parts.</summary>
    public static SuperDropSendEvent ListSent => new(SuperDropSendEventKind.ListSent);
    /// <summary>Every file has gone out.</summary>
    public static SuperDropSendEvent AllSent => new(SuperDropSendEventKind.AllSent);
    public static SuperDropSendEvent UserCancelled => new(SuperDropSendEventKind.UserCancelled);
    public static SuperDropSendEvent AnswerTimeout => new(SuperDropSendEventKind.AnswerTimeout);
    public static SuperDropSendEvent HelloTimeout => new(SuperDropSendEventKind.HelloTimeout);
    /// <summary>The line stood still: 60 s with no sign of life (§9.3 rule 12) or, with §13 agreed, 15 s with no byte received (§13.2).</summary>
    public static SuperDropSendEvent IdleTimeout => new(SuperDropSendEventKind.IdleTimeout);
    public static SuperDropSendEvent ConnectionClosed => new(SuperDropSendEventKind.ConnectionClosed);
    /// <summary>The key the line showed is not the ID the person picked (the TLS check said no).</summary>
    public static SuperDropSendEvent WrongComputer => new(SuperDropSendEventKind.WrongComputer);
    /// <summary>A file could not be read to the end (gone, shorter or longer than listed).</summary>
    public static SuperDropSendEvent DiskFailed => new(SuperDropSendEventKind.DiskFailed);
    /// <summary>Resume: the files from <c>next</c> on were looked at again (§13.6). <paramref name="changes"/>: those whose size is not what the list says, in list order.</summary>
    public static SuperDropSendEvent ChangesChecked(IReadOnlyList<SuperDropSizeChange> changes) => new(SuperDropSendEventKind.ChangesChecked, null, changes);
}
