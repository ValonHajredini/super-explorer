using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>A computer as a transfer names it: the ID is the one the TLS handshake proved (receiver) or the one the person picked (sender).</summary>
public sealed record SuperDropPeerRef(SuperDropId Id, string Name, string Os);

public enum SuperDropIncomingState { Asking, Receiving, Saved, Declined, TimedOut, Cancelled, Failed, Paused, NoContact }

public enum SuperDropOutgoingState { Preparing, Waiting, Declined, NoAnswer, Sending, Sent, Cancelled, Failed, Paused, NoContact }

/// <summary>The pairing a line carried (with a file or alone): what the card shows (§14.3-§14.6).</summary>
public sealed class SuperDropPairingInfo
{
    public required string Id { get; init; }
    public required SuperDropPeerRef Peer { get; init; }
    /// <summary>The other computer asked (this one is the responder).</summary>
    public bool Incoming { get; init; }
    /// <summary>A pairing with no file (§14.6).</summary>
    public bool Alone { get; internal set; }
    /// <summary>"482 913", once both nonces are known.</summary>
    public string? Code { get; internal set; }
    public bool? MyPress { get; internal set; }
    public bool? PeerPress { get; internal set; }
    /// <summary>null while it is going on.</summary>
    public SuperDropPairingResult? Result { get; internal set; }
    /// <summary>True while this person has a button to press.</summary>
    public bool NeedsPress => Code is not null && Result is null && MyPress is null;
    /// <summary>The name of a computer this one trusts that has the same name as the peer but another ID (§14.11): the card says "Not the NAME you trust".</summary>
    public string? LookalikeOf { get; internal set; }
    /// <summary>How it ended, in the words of §14 (empty while it goes on).</summary>
    public string Sentence { get; internal set; } = "";
    public event Action<SuperDropPairingInfo>? Changed;
    internal void Raise() { try { Changed?.Invoke(this); } catch (Exception) { /* a handler of the app must never stop a transfer */ } }
}

/// <summary>What both kinds of transfer object share. Properties are read from any thread; <see cref="Changed"/> may come on any thread (one event per change).</summary>
public abstract class SuperDropTransferBase
{
    public string TransferId { get; internal set; } = "";
    public SuperDropPeerRef Peer { get; internal set; } = null!;
    public DateTimeOffset Started { get; init; } = DateTimeOffset.UtcNow;
    /// <summary>The computer is trusted (by its proven ID) at the time the transfer began.</summary>
    public bool PeerTrusted { get; internal set; }
    /// <summary>The name of a computer you trust that this one is not, but calls itself the same (§14.9); null = not a lookalike.</summary>
    public string? LookalikeOf { get; internal set; }
    /// <summary>The offer: counts, size, top-level names (§9.3).</summary>
    public SuperDropMessage.Offer? Offer { get; internal set; }
    /// <summary>Bytes of the stream so far (every line) and in all.</summary>
    public long Bytes { get; internal set; }
    public long TotalBytes { get; internal set; }
    public int FilesDone { get; internal set; }
    public int Files { get; internal set; }
    public string? CurrentFile { get; internal set; }
    /// <summary>The names the receiver changed to fit its system (§11.8); null = none.</summary>
    public SuperDropNamesReport? NamesChanged { get; internal set; }
    /// <summary>Links that were not sent (§9.9).</summary>
    public int Links { get; internal set; }
    public SuperDropRoadKind? Road { get; internal set; }
    public int Lines { get; internal set; } = 1;
    public int PeakLines { get; internal set; } = 1;
    /// <summary>Ticks of the clock at the last change of <see cref="Bytes"/> and when the data began: what a speed is worked out from.</summary>
    public DateTimeOffset DataStarted { get; internal set; }
    public DateTimeOffset LastActivity { get; internal set; }
    /// <summary>The words shown on the row (§9.4); null while nothing is to be said.</summary>
    public string? Sentence { get; internal set; }
    /// <summary>The outcome that ended it (or <see cref="SuperDropWireOutcome.Paused"/>); null while it goes on.</summary>
    public SuperDropWireOutcome? Outcome { get; internal set; }
    /// <summary>A pairing the line carried, if any.</summary>
    public SuperDropPairingInfo? Pairing { get; internal set; }
    /// <summary>A paused transfer: the last time the other computer was in contact and the attempts made since.</summary>
    public DateTimeOffset? LastContact { get; internal set; }
    public int Attempts { get; internal set; }
    /// <summary>The transfer was agreed with resume (§13): a broken line pauses it.</summary>
    public bool CanResume { get; internal set; }
    public bool IsFinished { get; internal set; }
    public event Action<SuperDropTransferBase>? Changed;
    internal void Raise() { try { Changed?.Invoke(this); } catch (Exception) { /* a handler of the app must never stop a transfer */ } }
}

/// <summary>A question or transfer coming in. The card, the notification and the row are all made from this.</summary>
public sealed class SuperDropIncoming : SuperDropTransferBase
{
    public SuperDropIncomingState State { get; internal set; } = SuperDropIncomingState.Asking;
    /// <summary>The first answer wins (§9.5, NB3).</summary>
    public required SuperDropQuestionState Question { get; init; }
    /// <summary>The question has no Accept: the files do not fit (<see cref="TooLargeLimit"/>: one file is over what the volume can hold).</summary>
    public bool HasRoom { get; internal set; } = true;
    public long? TooLargeLimit { get; internal set; }
    /// <summary>Where the top-level items landed (full paths).</summary>
    public IReadOnlyList<string> SavedPaths { get; internal set; } = [];
    /// <summary>Accepted without a card because the person said so for this computer (§16.7).</summary>
    public bool AcceptedWithoutAsking { get; internal set; }
    /// <summary>One sentence about Mac-only data the disk could not keep (§12.9), or null.</summary>
    public string? MacDataNote { get; internal set; }
    public string DestinationFolder { get; internal set; } = "";
}

/// <summary>A transfer going out.</summary>
public sealed class SuperDropOutgoing : SuperDropTransferBase
{
    public SuperDropOutgoingState State { get; internal set; } = SuperDropOutgoingState.Preparing;
    /// <summary>The files and folders the person picked.</summary>
    public required IReadOnlyList<string> Sources { get; init; }
    /// <summary>Places in the queue of the computer: 0 = this one is on the line.</summary>
    public int QueuePosition { get; internal set; }
    /// <summary>The biggest the receiving volume can hold, when it said so (§10.3).</summary>
    public long? TooLargeLimit { get; internal set; }
    public int? WaitSeconds { get; internal set; }
    /// <summary>After a resume: a file the receiver would not take, in words (§13.6).</summary>
    public string? SkippedNote { get; internal set; }
}

/// <summary>The result of connecting by an address (§19.4): the computer found, or the sentence.</summary>
public sealed record SuperDropConnectResult(SuperDropPeerRef? Found, string? Sentence, SuperDropMessage.Hello? Hello = null, System.Net.IPEndPoint? Endpoint = null, SuperDropIncompatibility? Incompatible = null);
