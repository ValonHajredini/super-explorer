using System.Security.Cryptography;

namespace SuperExplorer.Core.SuperDrop;

// NB16 (rule book §23.7–§23.9): what a computer that passes envelopes on may decide, and what it remembers while it does. A relay reads only the outer
// header; it never opens a sealed part it is not addressed to, and everything it keeps is bounded and expires.

/// <summary>The limits of §23.3 / §23.7, in one place.</summary>
public static class SuperDropPassOnLimits
{
    /// <summary>The duplicate-check set: at most this many message numbers, each kept this long.</summary>
    public const int SeenCapacity = 512;
    public const double SeenSeconds = 60.0;
    /// <summary>A computer passes on at most this many envelopes in a minute for one recipient token, and this many in all.</summary>
    public const int PerRecipientPerMinute = 6;
    public const int TotalPerMinute = 30;
    /// <summary>The same for what a computer originates (its own sends).</summary>
    public const int OwnPerMinute = 12;
    /// <summary>At most this many short connections are open at once for passing on.</summary>
    public const int ConcurrentPasses = 3;
    /// <summary>The receiver's replay set: numbers it has opened, each kept this long (longer than the envelope's life plus skew).</summary>
    public const int ReplayCapacity = 256;
    public const double ReplaySeconds = 120.0;
    /// <summary>The one-time ticket's life and the most that wait at once.</summary>
    public const double TicketSeconds = 120.0;
    public const int TicketCapacity = 16;
    /// <summary>Urgent envelopes wait in a queue of this size when all passing links are in use.</summary>
    public const int QueueCapacity = 8;
}

public enum SuperDropPassOnDrop { Malformed, Expired, Duplicate, NoHopsLeft, RateLimited, SwitchedOff, Nobody, NoOneToPassTo }

/// <summary>What a relay does with an envelope it hears.</summary>
public abstract record SuperDropPassOnDecision
{
    /// <summary>It is for this computer: open it (the caller then runs the admitter).</summary>
    public sealed record Open : SuperDropPassOnDecision;
    /// <summary>Pass it on to the computers within reach, with one hop fewer.</summary>
    public sealed record Pass(SuperDropPassOnEnvelope Envelope) : SuperDropPassOnDecision;
    /// <summary>Do nothing, and say why in the counts.</summary>
    public sealed record Drop(SuperDropPassOnDrop Why) : SuperDropPassOnDecision;

    public string Word => this switch { Open => "open", Pass => "pass", Drop d => char.ToLowerInvariant(d.Why.ToString()[0]) + d.Why.ToString()[1..], _ => "" };
}

/// <summary>A bounded set of recent message numbers with an expiry: the duplicate check of a relay and the replay check of a receiver.</summary>
public sealed class SuperDropPassOnNumbers
{
    private readonly List<(string Number, DateTimeOffset At)> _entries = [];
    public int Capacity { get; }
    public double Seconds { get; }

    public SuperDropPassOnNumbers(int capacity, double seconds) { Capacity = capacity; Seconds = seconds; }

    public int Count => _entries.Count;

    private void Expire(DateTimeOffset now) => _entries.RemoveAll(e => Math.Abs((now - e.At).TotalSeconds) > Seconds);

    public bool Contains(ReadOnlySpan<byte> number, DateTimeOffset now)
    {
        var key = SuperDropRadioBytes.Hex(number);
        return _entries.Any(e => e.Number == key && Math.Abs((now - e.At).TotalSeconds) <= Seconds);
    }

    /// <summary>True when the number is new (and is now kept); false for one already seen. The oldest goes first when full.</summary>
    public bool Insert(ReadOnlySpan<byte> number, DateTimeOffset now)
    {
        Expire(now);
        var key = SuperDropRadioBytes.Hex(number);
        if (_entries.Any(e => e.Number == key)) return false;
        _entries.Add((key, now));
        if (_entries.Count > Capacity) _entries.RemoveRange(0, _entries.Count - Capacity);
        return true;
    }
}

/// <summary>A sliding one-minute count, per key and in all.</summary>
public sealed class SuperDropPassOnRate
{
    private readonly List<(string Key, DateTimeOffset At)> _hits = [];
    public int PerKey { get; }
    public int Total { get; }

    public SuperDropPassOnRate(int perKey = SuperDropPassOnLimits.PerRecipientPerMinute, int total = SuperDropPassOnLimits.TotalPerMinute) { PerKey = perKey; Total = total; }

    /// <summary>Count one pass for <paramref name="key"/> unless a limit is reached; a refused one is not counted.</summary>
    public bool Allow(string key, DateTimeOffset now)
    {
        _hits.RemoveAll(h => (now - h.At).TotalSeconds >= 60);
        if (_hits.Count >= Total || _hits.Count(h => h.Key == key) >= PerKey) return false;
        _hits.Add((key, now));
        return true;
    }

    public int Used(DateTimeOffset now) => _hits.Count(h => (now - h.At).TotalSeconds < 60);
}

/// <summary>What the relay engine keeps (§23.7). Pure: the clock, the computer's current tokens and its switches are handed in, never read.</summary>
public sealed class SuperDropPassOnRelay
{
    public sealed class Counts
    {
        public int Heard { get; set; }
        public int Passed { get; set; }
        public int Opened { get; set; }
        public Dictionary<string, int> Dropped { get; } = new();
    }

    public SuperDropPassOnNumbers Seen { get; } = new(SuperDropPassOnLimits.SeenCapacity, SuperDropPassOnLimits.SeenSeconds);
    public SuperDropPassOnRate Rate { get; } = new();
    public Counts Count { get; } = new();

    private SuperDropPassOnDecision Drop(SuperDropPassOnDrop why)
    {
        var word = char.ToLowerInvariant(why.ToString()[0]) + why.ToString()[1..];
        Count.Dropped[word] = Count.Dropped.GetValueOrDefault(word) + 1;
        return new SuperDropPassOnDecision.Drop(why);
    }

    /// <summary>
    /// The decision for one envelope heard (§23.7). Order: bytes, time, duplicate, is it mine, switches, nobody, hops, anyone to pass to, rate. Only the outer header is read.
    /// </summary>
    /// <param name="myTokens">The 12-byte tokens this computer advertises for the epochs it still answers to (lower-case hex).</param>
    /// <param name="passesForOthers">"Help pass signals on".</param>
    public SuperDropPassOnDecision Decide(
        ReadOnlySpan<byte> bytes, DateTimeOffset now, IReadOnlySet<string> myTokens, bool passesForOthers, bool nobodyHere = false, bool anyoneToPassTo = true)
    {
        Count.Heard++;
        var parsed = SuperDropPassOnEnvelope.Parse(bytes);
        if (!parsed.IsSuccess) return Drop(SuperDropPassOnDrop.Malformed);
        var envelope = parsed.Value!;
        var h = envelope.Header;
        var t = now.ToUnixTimeMilliseconds() / 1000.0;
        // The outer expiry is the relay's own check: never past, and never further ahead than the life plus the skew.
        if (t > h.Expiry || h.Expiry - t > SuperDropPass_Life) return Drop(SuperDropPassOnDrop.Expired);
        // A duplicate is dropped whether it is for this computer or not: the same number twice is an echo of the first.
        if (!Seen.Insert(h.Number, now)) return Drop(SuperDropPassOnDrop.Duplicate);
        if (myTokens.Contains(SuperDropRadioBytes.Hex(h.Recipient))) { Count.Opened++; return new SuperDropPassOnDecision.Open(); }
        if (!passesForOthers) return Drop(SuperDropPassOnDrop.SwitchedOff);
        if (nobodyHere) return Drop(SuperDropPassOnDrop.Nobody);
        if (envelope.Passed() is not { } next) return Drop(SuperDropPassOnDrop.NoHopsLeft);
        if (!anyoneToPassTo) return Drop(SuperDropPassOnDrop.NoOneToPassTo);
        if (!Rate.Allow(SuperDropRadioBytes.Hex(h.Recipient), now)) return Drop(SuperDropPassOnDrop.RateLimited);
        Count.Passed++;
        return new SuperDropPassOnDecision.Pass(next);
    }

    private const int SuperDropPass_Life = SuperDropPassOn.Lifetime + SuperDropPassOn.Skew;
}

/// <summary>The one-time ticket of §23.8: made by the receiver of a passed-on question when it accepts, presented by the sender on the TLS line so the same question is not asked twice.</summary>
public sealed class SuperDropPassOnTickets
{
    private sealed record Entry(byte[] Ticket, SuperDropId Sender, byte[] Digest, DateTimeOffset Made);
    private readonly List<Entry> _entries = [];

    public int Count => _entries.Count;

    private void Expire(DateTimeOffset now) => _entries.RemoveAll(e => (now - e.Made).TotalSeconds > SuperDropPassOnLimits.TicketSeconds);

    /// <summary>Remember a new ticket for <paramref name="sender"/>, bound to the digest of what was asked. <paramref name="random"/> must be 16 bytes.</summary>
    public byte[]? Make(SuperDropId sender, byte[] digest, DateTimeOffset now, byte[] random)
    {
        if (random.Length != 16) return null;
        Expire(now);
        _entries.Add(new Entry((byte[])random.Clone(), sender, digest, now));
        if (_entries.Count > SuperDropPassOnLimits.TicketCapacity) _entries.RemoveRange(0, _entries.Count - SuperDropPassOnLimits.TicketCapacity);
        return random;
    }

    public byte[]? Make(SuperDropId sender, byte[] digest, DateTimeOffset now) => Make(sender, digest, now, RandomNumberGenerator.GetBytes(16));

    /// <summary>Spend a ticket: true once, for the same sender and the same digest, within its life. Every other try is false and a wrong try spends nothing.</summary>
    public bool Spend(byte[] ticket, SuperDropId sender, byte[] digest, DateTimeOffset now)
    {
        Expire(now);
        var index = _entries.FindIndex(e => e.Ticket.AsSpan().SequenceEqual(ticket));
        if (index < 0) return false;
        if (_entries[index].Sender != sender || !_entries[index].Digest.AsSpan().SequenceEqual(digest)) return false;
        _entries.RemoveAt(index);
        return true;
    }

    /// <summary>What a ticket is bound to: the number of items and the total bytes the question named.</summary>
    public static byte[] Digest(uint items, ulong bytes) =>
        SHA256.HashData(SuperDropRadioBytes.Join(SuperDropRadioBytes.Ascii("superdrop-ticket-1"), SuperDropRadioBytes.U32(items), SuperDropRadioBytes.U64(bytes)));
}

/// <summary>§23.8 "network first": how a send to a computer is routed.</summary>
public abstract record SuperDropPassOnRoute
{
    /// <summary>The ordinary line: the computer is on the map by the network, or was typed (§19).</summary>
    public sealed record Network : SuperDropPassOnRoute;
    /// <summary>A sealed question over Bluetooth, to the computer's token.</summary>
    public sealed record PassOn(byte[] Token, int Steps) : SuperDropPassOnRoute;
    /// <summary>Nothing reaches it.</summary>
    public sealed record Unreachable : SuperDropPassOnRoute;

    public static SuperDropPassOnRoute Choose(bool onNetwork, (byte[] Token, int Steps)? passedOn, bool haveKey, bool helpAllowed)
    {
        if (onNetwork) return new Network();
        if (helpAllowed && haveKey && passedOn is { } p) return new PassOn(p.Token, p.Steps);
        return new Unreachable();
    }

    /// <summary>What the test state calls the route that was taken.</summary>
    public string Word => this switch { Network => "network", PassOn => "passOn", _ => "not reached through anyone" };
}

/// <summary>The sentences of §23.8. Words only; nothing here decides.</summary>
public static class SuperDropPassOnText
{
    public static string NoNetwork(string @this, string other) => $"There’s no network between this {@this} and {other}, so nothing was sent.";
    public static string CannotReach(string name) => $"“{name}” can’t be reached right now.";
    /// <summary>The map's line under a far computer: the relay's name when it is trusted or visible, else "another computer" (empty).</summary>
    public static string ReachedThrough(string relay) => relay.Length == 0 ? "Reached through another computer" : $"Reached through {relay}";
}

/// <summary>The decision the admitter (§14.7, §14.8, §16.4) gives for a sender, before any card, notification, badge or sound exists. The people lane's admitter implements it.</summary>
public interface ISuperDropPassOnAdmitter
{
    SuperDropPassOnAdmission Admit(SuperDropId sender);
}

public abstract record SuperDropPassOnAdmission
{
    public sealed record Blocked : SuperDropPassOnAdmission;
    public sealed record Limited(int WaitSeconds) : SuperDropPassOnAdmission;
    public sealed record Show : SuperDropPassOnAdmission;
}

/// <summary>§23.8: what a computer does with a passed-on question it has opened. The same admitter as a direct question decides before anything is shown.</summary>
public static class SuperDropPassOnReceiving
{
    public abstract record Verdict
    {
        /// <summary>The inner message is not a question, or its key is not the key the envelope was signed with.</summary>
        public sealed record Malformed : Verdict;
        public sealed record RefusedBlocked : Verdict;
        public sealed record RefusedLimited(int WaitSeconds) : Verdict;
        /// <summary>Show it (a card, as for a direct question).</summary>
        public sealed record Show(SuperDropPassOnQuestion Question) : Verdict;
    }

    public static Verdict Judge(SuperDropPassOnMessage.Opened opened, ISuperDropPassOnAdmitter admitter)
    {
        if (SuperDropPassOnQuestion.Parse(opened.Unsigned) is not { } question || !question.IdentityKey.AsSpan().SequenceEqual(opened.SenderKey)) return new Verdict.Malformed();
        return admitter.Admit(opened.Sender) switch
        {
            SuperDropPassOnAdmission.Blocked => new Verdict.RefusedBlocked(),
            SuperDropPassOnAdmission.Limited l => new Verdict.RefusedLimited(l.WaitSeconds),
            _ => new Verdict.Show(question),
        };
    }
}

/// <summary>The switch "Help pass signals on" (§23.11), shared by the app and the login helper. Settings namespace <c>superdrop-passon</c>.</summary>
public sealed record SuperDropPassOnSettings(bool? Help = null)
{
    public const string Namespace = "superdrop-passon";
}

public static class SuperDropPassOnSwitch
{
    /// <summary>The person's choice, else the default (both of NB15's switches on).</summary>
    public static bool HelpOn(SuperDropPassOnSettings stored, bool bothBackgroundSwitchesOn) => stored.Help ?? bothBackgroundSwitchesOn;

    /// <summary>Whether the login helper carries signals for others right now: every condition must hold, any one going false stops it at once.</summary>
    public static bool HelperPasses(SuperDropPassOnSettings stored, bool backgroundSwitch, bool bluetoothSwitch, bool asleep, bool nobody) =>
        backgroundSwitch && bluetoothSwitch && !asleep && !nobody && HelpOn(stored, true);
}
