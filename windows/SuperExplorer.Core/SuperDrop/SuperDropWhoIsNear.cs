namespace SuperExplorer.Core.SuperDrop;

// NB16 (rule book §23.9–§23.10): the small "who is near" message the computers that keep Bluetooth watch pass on, and what a computer makes of it.
// Only rotating tokens and distances travel in it: never a name, never a key, never an ID.

public static class SuperDropWhoIsNear
{
    public const byte Version = 1;
    public const byte Type = 3;
    /// <summary>At most this many entries in one message (header 15 bytes + 27 per entry).</summary>
    public const int MaxEntries = 24;
    public const int EntryBytes = 27;
    public const int HeaderBytes = 15;
    /// <summary>An entry that came through this many computers is not passed on again (steps = age + 1, at most 3).</summary>
    public const int MaxAge = SuperDropPassOn.MaxSteps - 1;
    /// <summary>A computer sends its message this often while it keeps watch, and a far computer's entry lives this long after it was last heard.</summary>
    public const double SendSeconds = 15.0;
    public const double EntrySeconds = 60.0;
    /// <summary>The most far computers a computer keeps entries for.</summary>
    public const int FarCapacity = 64;
    public const int MaxDecimetres = 65535;

    public sealed record Entry(byte[] A, byte[] B, ushort Decimetres, byte Age)
    {
        public double Metres => Decimetres / 10.0;
        public int Steps => Age + 1;
        public bool Equals(Entry? other) => other is not null && A.AsSpan().SequenceEqual(other.A) && B.AsSpan().SequenceEqual(other.B) && Decimetres == other.Decimetres && Age == other.Age;
        public override int GetHashCode() => HashCode.Combine(Decimetres, Age);
    }

    public sealed record Message(byte[] From, IReadOnlyList<Entry> Entries)
    {
        public bool Equals(Message? other) => other is not null && From.AsSpan().SequenceEqual(other.From) && Entries.SequenceEqual(other.Entries);
        public override int GetHashCode() => Entries.Count;
    }

    public static ushort ToDecimetres(double metres) => (ushort)Math.Min(MaxDecimetres, Math.Max(1, Math.Round(metres * 10, MidpointRounding.AwayFromZero)));

    public static byte[]? Encode(Message message)
    {
        if (message.From.Length != SuperDropPassOn.TokenBytes || message.Entries.Count > MaxEntries) return null;
        var parts = new List<byte[]> { new byte[] { Version, Type }, message.From, new byte[] { (byte)message.Entries.Count } };
        foreach (var e in message.Entries)
        {
            if (e.A.Length != SuperDropPassOn.TokenBytes || e.B.Length != SuperDropPassOn.TokenBytes || e.Age > MaxAge) return null;
            parts.Add(e.A);
            parts.Add(e.B);
            parts.Add(SuperDropRadioBytes.U16(e.Decimetres));
            parts.Add(new byte[] { e.Age });
        }
        return SuperDropRadioBytes.Join(parts.ToArray());
    }

    public static Message? Parse(ReadOnlySpan<byte> bytes)
    {
        const int token = SuperDropPassOn.TokenBytes;
        var r = new SuperDropRadioBytes.Reader(bytes);
        if (!r.U8(out var version) || version != Version || !r.U8(out var type) || type != Type || !r.Take(token, out var from) || !r.U8(out var count) || count > MaxEntries) return null;
        var entries = new List<Entry>();
        for (var i = 0; i < count; i++)
        {
            if (!r.Take(token, out var a) || !r.Take(token, out var b) || !r.U16(out var d) || !r.U8(out var age) || age > MaxAge) return null;
            entries.Add(new Entry(a.ToArray(), b.ToArray(), d, age));
        }
        return r.Remaining == 0 ? new Message(from.ToArray(), entries) : null;
    }

    /// <summary>What to say next: the sender's own measurements (age 0) and what it heard that may still travel (age + 1), cut at <see cref="MaxEntries"/>.</summary>
    public static Message Compose(byte[] me, IReadOnlyList<(byte[] Token, double Metres)> measured, IReadOnlyList<Entry> learned)
    {
        var entries = measured.Select(m => new Entry(me, m.Token, ToDecimetres(m.Metres), 0)).ToList();
        var seen = new HashSet<string>(entries.Select(e => PairKey(e.A, e.B)));
        foreach (var e in learned.OrderBy(e => e.Age))
        {
            if (e.Age + 1 > MaxAge) continue;
            var key = PairKey(e.A, e.B);
            if (e.A.AsSpan().SequenceEqual(me) || e.B.AsSpan().SequenceEqual(me) || seen.Contains(key)) continue;
            seen.Add(key);
            entries.Add(new Entry(e.A, e.B, e.Decimetres, (byte)(e.Age + 1)));
        }
        return new Message(me, entries.Take(MaxEntries).ToList());
    }

    internal static string PairKey(byte[] a, byte[] b)
    {
        var x = SuperDropRadioBytes.Hex(a);
        var y = SuperDropRadioBytes.Hex(b);
        return string.CompareOrdinal(x, y) < 0 ? x + y : y + x;
    }
}

/// <summary>What a computer knows of computers it does not hear itself (§23.10): the entries of "who is near" messages, each with the time it was heard.</summary>
public sealed class SuperDropFarBook
{
    public sealed record Far(string Token, string Relay, double Metres, int Steps, DateTimeOffset HeardAt);
    public sealed record Edge(string A, string B, double Metres, double Factor);

    private readonly Dictionary<string, IReadOnlyList<SuperDropWhoIsNear.Entry>> _entries = new();
    private readonly Dictionary<string, DateTimeOffset> _times = new();
    /// <summary>Messages this computer refused (malformed), counted.</summary>
    public int Refused { get; private set; }
    public int SenderCount => _entries.Count;

    /// <summary>Keep the newest message of each sender, at most <see cref="SuperDropWhoIsNear.FarCapacity"/> senders (the oldest go).</summary>
    public void Add(ReadOnlySpan<byte> bytes, DateTimeOffset now)
    {
        if (SuperDropWhoIsNear.Parse(bytes) is not { } message) { Refused++; return; }
        var key = SuperDropRadioBytes.Hex(message.From);
        _entries[key] = message.Entries;
        _times[key] = now;
        if (_entries.Count > SuperDropWhoIsNear.FarCapacity)
        {
            var oldest = _times.MinBy(p => p.Value).Key;
            _entries.Remove(oldest);
            _times.Remove(oldest);
        }
    }

    public void Expire(DateTimeOffset now)
    {
        foreach (var key in _times.Where(p => (now - p.Value).TotalSeconds > SuperDropWhoIsNear.EntrySeconds).Select(p => p.Key).ToList())
        {
            _entries.Remove(key);
            _times.Remove(key);
        }
    }

    public void Forget(string sender) { _entries.Remove(sender); _times.Remove(sender); }

    private bool Alive(string sender, DateTimeOffset now) => _times.TryGetValue(sender, out var t) && (now - t).TotalSeconds <= SuperDropWhoIsNear.EntrySeconds;

    /// <summary>The entries of every live message, for the next message to say.</summary>
    public IReadOnlyList<SuperDropWhoIsNear.Entry> Learned(DateTimeOffset now) =>
        _entries.Where(p => Alive(p.Key, now)).SelectMany(p => p.Value).ToList();

    /// <summary>Every live entry as "a computer this one does not hear, through a relay", one per far computer with the fewest steps.</summary>
    public IReadOnlyList<Far> FarComputers(DateTimeOffset now, IReadOnlySet<string> heard, IReadOnlySet<string> mine)
    {
        var best = new Dictionary<string, Far>();
        foreach (var (sender, list) in _entries)
        {
            if (!Alive(sender, now)) continue;
            foreach (var e in list)
            {
                var a = SuperDropRadioBytes.Hex(e.A);
                var b = SuperDropRadioBytes.Hex(e.B);
                foreach (var (relay, other) in new[] { (a, b), (b, a) })
                {
                    if (relay == other || mine.Contains(other) || heard.Contains(other) || other == sender) continue;
                    // age 0: the sender measured it itself; older: it was told on by the sender
                    if (e.Age == 0 && relay != sender) continue;
                    var far = new Far(other, e.Age == 0 ? sender : relay, e.Metres, e.Steps, _times[sender]);
                    if (best.TryGetValue(other, out var old) && (old.Steps, old.Metres).CompareTo((far.Steps, far.Metres)) <= 0) continue;
                    best[other] = far;
                }
            }
        }
        return best.Values.OrderBy(f => f.Steps).ThenBy(f => f.Token, StringComparer.Ordinal).ToList();
    }

    /// <summary>The distances for the layout: every live entry as a pair of names, a length in metres and a weight factor of 0.5 for each step after the first.</summary>
    public IReadOnlyList<Edge> Edges(DateTimeOffset now, Func<string, string?> resolve)
    {
        var output = new Dictionary<string, Edge>();
        foreach (var (sender, list) in _entries)
        {
            if (!Alive(sender, now)) continue;
            foreach (var e in list)
            {
                if (resolve(SuperDropRadioBytes.Hex(e.A)) is not { } a || resolve(SuperDropRadioBytes.Hex(e.B)) is not { } b || a == b) continue;
                var factor = Math.Pow(0.5, e.Steps - 1);
                var key = string.CompareOrdinal(a, b) < 0 ? a + "|" + b : b + "|" + a;
                if (output.TryGetValue(key, out var old) && old.Factor >= factor) continue;
                output[key] = new Edge(a, b, e.Metres, factor);
            }
        }
        return output.Values.ToList();
    }
}
