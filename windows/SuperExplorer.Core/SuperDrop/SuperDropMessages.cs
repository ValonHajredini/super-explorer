using System.Globalization;
using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>A top-level item the offer names (§9.3): its name as the sender calls it and whether it is a folder.</summary>
public sealed record SuperDropOfferItem(string Name, bool IsFolder = false);

/// <summary>One change the receiver made to a name (§11.8): the path as the sender wrote it and as it was written.</summary>
public sealed record SuperDropNameChange(string From, string To);

/// <summary>What the receiver tells the sender in <c>saved</c> about the names it changed (§9.3, §11.8). <see cref="Changes"/> holds at most 100; <see cref="Count"/> is how many there were.</summary>
public sealed record SuperDropNamesReport(int Count, IReadOnlyList<SuperDropNameChange> Changes);

/// <summary>A file whose size is not what the list said (§13.6).</summary>
public sealed record SuperDropSizeChange(int Index, long Size);

public enum SuperDropDeclineReason { Space, Busy, Size }

public enum SuperDropCancelReason { Person, Disk, Busy }

/// <summary>A file the receiver will not take at its new size (<c>go</c>, §13.6).</summary>
public sealed record SuperDropSkip(int Index, SuperDropDeclineReason Reason, long? Max = null);

/// <summary>One line of a <c>near</c> message (§20.4.3).</summary>
public sealed record SuperDropNearEntry(string Id, double Metres, int Samples)
{
    public const int MaxEntries = 64, MaxBytes = 8 * 1024;
}

/// <summary>The Bluetooth members of a hello (§20.3.5, §20.4): read only by a computer with Bluetooth arranging on, ignored by everybody else.</summary>
public sealed record SuperDropHelloSignal(bool SignalLine = false, byte[]? Key = null, ulong? Epoch = null, IReadOnlyList<string>? Tokens = null)
{
    public bool IsEmpty => !SignalLine && Key is null && Epoch is null;
}

/// <summary>Why a control frame is not a message the reader understands: the line is closed and nothing is answered (§9.1).</summary>
public enum SuperDropMessageErrorKind { NotJson, Missing, Invalid, UnknownType }

public sealed record SuperDropMessageError(SuperDropMessageErrorKind Kind, string Detail = "");

public readonly record struct SuperDropDecoded(SuperDropMessage? Message, SuperDropMessageError? Error)
{
    public bool IsOk => Message is not null;
}

/// <summary>One message of a Super Drop line: the JSON object of a control frame. <c>t</c> names it; members this reader does not know are ignored (§9.8).</summary>
public abstract record SuperDropMessage
{
    /// <summary>The first frame in each direction (§9.2). The optional members say what else this computer speaks.</summary>
    public sealed record Hello(IReadOnlyList<int> Versions, string Name, string Os) : SuperDropMessage
    {
        /// <summary>NB12 (§19.4): the app's version, as §2.1 says; null = none.</summary>
        public string? AppVersion { get; init; }
        /// <summary>The oldest protocol number still spoken (1 when absent).</summary>
        public int OldestVersion { get; init; } = 1;
        /// <summary><c>resume:1</c> (§13.2).</summary>
        public bool CanResume { get; init; }
        /// <summary><c>pair:1</c> (§14.2).</summary>
        public bool CanPair { get; init; }
        /// <summary><c>lines:N</c> (§15.2), 1 … 4.</summary>
        public int Lines { get; init; } = 1;
        public SuperDropHelloSignal Signal { get; init; } = new();
        /// <summary>The number of lines this computer takes for one transfer: more than one only together with <c>resume</c> (§15.2).</summary>
        public int EffectiveLines => CanResume ? Math.Clamp(Lines, 1, 4) : 1;
    }

    public sealed record Offer(string Id, int Count, int Folders, long Size, int Top, IReadOnlyList<SuperDropOfferItem> Items) : SuperDropMessage
    {
        public const int MaxNameBytes = 1024, MaxKindBytes = 255, MaxItems = 20;
        public const long MaxSize = SuperDropJsonNumber.MaxInteger;
        /// <summary>How many links the sender left out (§9.9).</summary>
        public int Links { get; init; }
        /// <summary>The size of the biggest single file; 0 = not said (§10.3).</summary>
        public long Largest { get; init; }
        public string Kind { get; init; } = "";
        /// <summary>NB16 (§23.8): the one-time ticket of a passed-on question the person already accepted (32 lower-case hex digits); empty = an ordinary question.</summary>
        public string Ticket { get; init; } = "";
        public int ItemCount => Count + Folders;
        public bool IsOneFile => Top == 1 && Count == 1 && Folders == 0;
        public string Name => Items.Count > 0 ? Items[0].Name : "";
    }

    public sealed record ListPart(string Id, int Part, IReadOnlyList<SuperDropEntry> Entries, bool Last) : SuperDropMessage;

    /// <summary><c>tok</c> (§15.2): the line token the receiver hands out when both computers speak <c>lines</c>.</summary>
    public sealed record Accept(string Id, string? Token = null) : SuperDropMessage;

    /// <summary><c>max</c> goes with the reason size, <c>wait</c> with the reason busy (§14.8).</summary>
    public sealed record Decline(string Id, SuperDropDeclineReason? Reason = null, long? Max = null, int? Wait = null) : SuperDropMessage;

    public sealed record Cancel(string Id, SuperDropCancelReason? Reason = null) : SuperDropMessage;

    /// <summary>The bytes of file entry <c>i</c> follow; <c>at</c> is the offset of the first data frame (§13.4).</summary>
    public sealed record File(string Id, int Index, long At = 0) : SuperDropMessage;

    public sealed record FileEnd(string Id, int Index, string Sha256) : SuperDropMessage;

    public sealed record Done(string Id) : SuperDropMessage;

    public sealed record Saved(string Id, SuperDropNamesReport? Names = null) : SuperDropMessage;

    /// <summary><c>code</c>: version · checksum · size · protocol · busy · space · disk · internal · unknown · later. <c>wait</c>: with busy, seconds (§14.8).</summary>
    public sealed record Error(string Code, string? Id = null, int? Index = null, int? Wait = null) : SuperDropMessage;

    public sealed record Ping : SuperDropMessage;

    public sealed record Resume(string Id) : SuperDropMessage;

    public sealed record Have(string Id, int Next, long At) : SuperDropMessage;

    public sealed record Change(string Id, IReadOnlyList<SuperDropSizeChange> Files) : SuperDropMessage;

    public sealed record Go(string Id, IReadOnlyList<SuperDropSkip> Skip, string? Token = null) : SuperDropMessage;

    public sealed record Join(string Id, string Token) : SuperDropMessage;

    public sealed record Joined(string Id) : SuperDropMessage;

    public sealed record Pair(string Commit, bool Alone = false) : SuperDropMessage;

    public sealed record PairNonce(string Nonce) : SuperDropMessage;

    public sealed record PairOpen(string Nonce) : SuperDropMessage;

    public sealed record PairMatch(bool Ok) : SuperDropMessage;

    public sealed record PairWant : SuperDropMessage;

    public sealed record Near(ulong Epoch, IReadOnlyList<SuperDropNearEntry> Entries) : SuperDropMessage;
}

/// <summary>Reading and writing the control messages of a line (§9.3, §13.4, §14, §15, §20.4).</summary>
public static class SuperDropMessages
{
    /// <summary>How much of a <c>list</c> part a sender fills, and how many entries it holds at most (§9.3 rule 2).</summary>
    public const int ListPartBytes = 60_000, ListPartEntries = 2_000;
    /// <summary>How much of the <c>names</c> report of a <c>saved</c> is written (§11.8).</summary>
    public const int ReportBytes = 56_000;
    public const int MaxReported = 100;

    private sealed class Bad(SuperDropMessageErrorKind kind, string detail) : Exception(detail)
    {
        public SuperDropMessageError Error { get; } = new(kind, detail);
    }

    private static Bad Missing(string key) => new(SuperDropMessageErrorKind.Missing, key);
    private static Bad Invalid(string key) => new(SuperDropMessageErrorKind.Invalid, key);

    // MARK: reading

    /// <summary>The message of one control payload, or the reason it is none (the line is then closed with no answer).</summary>
    public static SuperDropDecoded Decode(ReadOnlySpan<byte> json)
    {
        if (json.Length > SuperDropFrame.MaxControlBytes) return Fail(SuperDropMessageErrorKind.NotJson);
        SuperDropJsonNode node;
        try { node = SuperDropJson.Parse(json); }
        catch (SuperDropJsonException e)
        {
            return e.IsDuplicate ? Fail(SuperDropMessageErrorKind.Invalid, "duplicate member") : Fail(SuperDropMessageErrorKind.NotJson);
        }
        if (node is not SuperDropJsonObject obj) return Fail(SuperDropMessageErrorKind.NotJson);
        try { return new(Read(obj, json.Length), null); }
        catch (Bad bad) { return new(null, bad.Error); }
    }

    private static SuperDropDecoded Fail(SuperDropMessageErrorKind kind, string detail = "") => new(null, new SuperDropMessageError(kind, detail));

    private static SuperDropMessage Read(SuperDropJsonObject o, int size)
    {
        if (o.Get("t") is null) throw Missing("t");
        if (o.Get("t") is not SuperDropJsonString typeNode) throw Missing("t");
        switch (typeNode.Value)
        {
            case "hello": return ReadHello(o);
            case "offer": return ReadOffer(o);
            case "list": return ReadList(o);
            case "file":
            {
                var id = TransferId(o);
                var index = Int(o, "i", 0, SuperDropPaths.MaxEntries);
                long at = 0;
                if (o.Get("at") is { } atNode)
                    at = atNode is SuperDropJsonNumber n && n.TryGetInteger(out var v) && v is >= 0 and <= SuperDropMessage.Offer.MaxSize ? v : throw Invalid("at");
                return new SuperDropMessage.File(id, (int)index, at);
            }
            case "fileend":
            {
                var id = TransferId(o);
                var index = Int(o, "i", 0, SuperDropPaths.MaxEntries);
                if (o.Get("sha256") is not { } hash) throw Missing("sha256");
                if (hash is not SuperDropJsonString digest || !SuperDropHex.IsLower(digest.Value, 64)) throw Invalid("sha256");
                return new SuperDropMessage.FileEnd(id, (int)index, digest.Value);
            }
            case "accept": return new SuperDropMessage.Accept(TransferId(o), Token(o));
            case "done": return new SuperDropMessage.Done(TransferId(o));
            case "saved": return new SuperDropMessage.Saved(TransferId(o), ReadNames(o.Get("names")));
            case "join":
            {
                var id = TransferId(o);
                return new SuperDropMessage.Join(id, Token(o) ?? throw Invalid("tok"));
            }
            case "joined": return new SuperDropMessage.Joined(TransferId(o));
            case "ping": return new SuperDropMessage.Ping();
            case "resume": return new SuperDropMessage.Resume(TransferId(o));
            case "have":
            {
                var id = TransferId(o);
                var next = Int(o, "next", 0, SuperDropPaths.MaxEntries);
                var at = Int(o, "at", 0, SuperDropMessage.Offer.MaxSize);
                return new SuperDropMessage.Have(id, (int)next, at);
            }
            case "change":
            {
                var id = TransferId(o);
                if (o.Get("files") is not { } raw) throw Missing("files");
                if (raw is not SuperDropJsonArray list || list.Items.Count > ListPartEntries) throw Invalid("files");
                var files = new List<SuperDropSizeChange>(list.Items.Count);
                foreach (var item in list.Items)
                {
                    if (item is not SuperDropJsonObject row || !TryInt(row, "i", 0, SuperDropPaths.MaxEntries, out var i) || !TryInt(row, "s", 0, SuperDropMessage.Offer.MaxSize, out var s))
                        throw Invalid("files");
                    files.Add(new SuperDropSizeChange((int)i, s));
                }
                return new SuperDropMessage.Change(id, files);
            }
            case "go":
            {
                var id = TransferId(o);
                var skip = new List<SuperDropSkip>();
                if (o.Get("skip") is { } raw)
                {
                    if (raw is not SuperDropJsonArray list || list.Items.Count > ListPartEntries) throw Invalid("skip");
                    foreach (var item in list.Items)
                    {
                        if (item is not SuperDropJsonObject row || !TryInt(row, "i", 0, SuperDropPaths.MaxEntries, out var i)
                            || row.Get("reason") is not SuperDropJsonString word || !TryReason(word.Value, out var reason) || reason == SuperDropDeclineReason.Busy)
                            throw Invalid("skip");
                        long? max = null;
                        if (reason == SuperDropDeclineReason.Size && TryInt(row, "max", 0, SuperDropMessage.Offer.MaxSize, out var m)) max = m;
                        skip.Add(new SuperDropSkip((int)i, reason, max));
                    }
                }
                return new SuperDropMessage.Go(id, skip, Token(o));
            }
            case "pair":
            {
                var commit = HexMember(o, "commit", 64);
                var alone = false;
                if (o.Get("alone") is { } flag) alone = flag is SuperDropJsonBool b ? b.Value : throw Invalid("alone");
                return new SuperDropMessage.Pair(commit, alone);
            }
            case "pairnonce": return new SuperDropMessage.PairNonce(HexMember(o, "n", 64));
            case "pairopen": return new SuperDropMessage.PairOpen(HexMember(o, "n", 64));
            case "pairmatch":
                if (o.Get("ok") is not { } ok) throw Missing("ok");
                return new SuperDropMessage.PairMatch(ok is SuperDropJsonBool okBool ? okBool.Value : throw Invalid("ok"));
            case "pairwant": return new SuperDropMessage.PairWant();
            case "near": return ReadNear(o, size);
            case "cancel":
            {
                var id = TransferId(o);
                SuperDropCancelReason? reason = null;
                if (o.Get("reason") is SuperDropJsonString word)
                    reason = word.Value switch { "person" => SuperDropCancelReason.Person, "disk" => SuperDropCancelReason.Disk, "busy" => SuperDropCancelReason.Busy, _ => null };
                return new SuperDropMessage.Cancel(id, reason);
            }
            case "decline":
            {
                var id = TransferId(o);
                SuperDropDeclineReason? reason = null;
                if (o.Get("reason") is SuperDropJsonString word && TryReason(word.Value, out var parsed)) reason = parsed;
                long? max = null;
                if (reason == SuperDropDeclineReason.Size && TryInt(o, "max", 0, SuperDropMessage.Offer.MaxSize, out var m)) max = m;
                int? wait = null;
                if (reason == SuperDropDeclineReason.Busy && TryInt(o, "wait", 1, 86_400, out var w)) wait = (int)w;
                return new SuperDropMessage.Decline(id, reason, max, wait);
            }
            case "error":
            {
                if (o.Get("code") is not { } codeNode) throw Missing("code");
                if (codeNode is not SuperDropJsonString code || SuperDropMacRules.Strict.GetByteCount(code.Value) > 32) throw Invalid("code");
                string? id = o.Get("id") is SuperDropJsonString idText && SuperDropHex.IsLower(idText.Value, 32) ? idText.Value : null;
                int? index = TryInt(o, "index", 0, SuperDropPaths.MaxEntries, out var i) ? (int)i : null;
                int? wait = TryInt(o, "wait", 1, 86_400, out var w) ? (int)w : null;
                return new SuperDropMessage.Error(code.Value, id, index, wait);
            }
            default:
                throw new Bad(SuperDropMessageErrorKind.UnknownType, typeNode.Value.Length > 32 ? typeNode.Value[..32] : typeNode.Value);
        }
    }

    private static bool TryReason(string word, out SuperDropDeclineReason reason)
    {
        switch (word)
        {
            case "space": reason = SuperDropDeclineReason.Space; return true;
            case "busy": reason = SuperDropDeclineReason.Busy; return true;
            case "size": reason = SuperDropDeclineReason.Size; return true;
            default: reason = default; return false;
        }
    }

    private static string TransferId(SuperDropJsonObject o)
    {
        if (o.Get("id") is not { } node) throw Missing("id");
        return node is SuperDropJsonString text && SuperDropHex.IsLower(text.Value, 32) ? text.Value : throw Invalid("id");
    }

    private static string? Token(SuperDropJsonObject o) =>
        o.Get("tok") is SuperDropJsonString text && SuperDropHex.IsLower(text.Value, 32) ? text.Value : null;

    private static string HexMember(SuperDropJsonObject o, string key, int length)
    {
        if (o.Get(key) is not { } node) throw Missing(key);
        return node is SuperDropJsonString text && SuperDropHex.IsLower(text.Value, length) ? text.Value : throw Invalid(key);
    }

    private static bool TryInt(SuperDropJsonObject o, string key, long min, long max, out long value)
    {
        value = 0;
        return o.Get(key) is SuperDropJsonNumber n && n.TryGetInteger(out value) && value >= min && value <= max;
    }

    private static long Int(SuperDropJsonObject o, string key, long min, long max)
    {
        if (o.Get(key) is not { } node) throw Missing(key);
        return node is SuperDropJsonNumber n && n.TryGetInteger(out var v) && v >= min && v <= max ? v : throw Invalid(key);
    }

    private static SuperDropMessage ReadHello(SuperDropJsonObject o)
    {
        if (o.Get("v") is not { } raw) throw Missing("v");
        if (raw is not SuperDropJsonArray list || list.Items.Count is 0 or > 16) throw Invalid("v");
        var versions = new List<int>();
        foreach (var item in list.Items)
        {
            if (item is not SuperDropJsonNumber n || !n.TryGetInteger(out var v) || v is < 1 or > 65535) throw Invalid("v");
            versions.Add((int)v);
        }
        var name = o.Get("name") is SuperDropJsonString nameText ? SuperDropWireText.HelloName(nameText.Value) : "";
        var os = o.Get("os") is SuperDropJsonString osText && osText.Value.Length <= 16 ? SuperDropWireText.AsciiLower(osText.Value) : "";
        string? appVersion = o.Get("av") is SuperDropJsonString av ? SuperDropWireText.ValidAppVersion(av.Value) : null;
        var oldest = 1;
        if (TryInt(o, "vmin", 1, 65535, out var vmin) && vmin <= versions.Max()) oldest = (int)vmin;
        var lines = TryInt(o, "lines", 1, 4, out var l) ? (int)l : 1;
        var signal = ReadSignal(o);
        return new SuperDropMessage.Hello(versions, name, os)
        {
            AppVersion = appVersion, OldestVersion = oldest, CanResume = TryInt(o, "resume", 1, 1, out _), CanPair = TryInt(o, "pair", 1, 1, out _), Lines = lines, Signal = signal,
        };
    }

    private static SuperDropHelloSignal ReadSignal(SuperDropJsonObject o)
    {
        var line = TryInt(o, "sig", 1, 1, out _);
        byte[]? key = null;
        if (o.Get("sk") is SuperDropJsonString sk && SuperDropHex.IsLower(sk.Value, 64)) key = Convert.FromHexString(sk.Value);
        ulong? epoch = null;
        IReadOnlyList<string>? tokens = null;
        if (TryInt(o, "be", 0, SuperDropJsonNumber.MaxInteger, out var be) && o.Get("bt") is SuperDropJsonArray bt && bt.Items.Count == 2)
        {
            var parsed = bt.Items.OfType<SuperDropJsonString>().Select(s => s.Value).Where(s => SuperDropHex.IsLower(s, 24)).ToList();
            if (parsed.Count == 2) { epoch = (ulong)be; tokens = parsed; }
        }
        return new SuperDropHelloSignal(line, key, epoch, tokens);
    }

    private static SuperDropMessage ReadOffer(SuperDropJsonObject o)
    {
        var id = TransferId(o);
        const long cap = SuperDropPaths.MaxEntries;
        var count = Int(o, "count", 0, cap);
        var folders = Int(o, "folders", 0, cap);
        var size = Int(o, "size", 0, SuperDropMessage.Offer.MaxSize);
        var top = Int(o, "top", 1, cap);
        if (count + folders > cap || top > count + folders) throw Invalid("count");
        if (o.Get("items") is not { } rawItems) throw Missing("items");
        if (rawItems is not SuperDropJsonArray list || list.Items.Count != Math.Min(top, SuperDropMessage.Offer.MaxItems)) throw Invalid("items");
        var items = new List<SuperDropOfferItem>(list.Items.Count);
        foreach (var element in list.Items)
        {
            if (element is not SuperDropJsonObject item || item.Get("name") is not SuperDropJsonString name || name.Value.Length == 0
                || SafeByteCount(name.Value) > SuperDropMessage.Offer.MaxNameBytes) throw Invalid("items");
            var folder = false;
            if (item.Get("folder") is { } flag) folder = flag is SuperDropJsonBool b ? b.Value : throw Invalid("items");
            items.Add(new SuperDropOfferItem(name.Value, folder));
        }
        long links = 0;
        if (o.Get("links") is { }) links = TryInt(o, "links", 0, cap, out var lv) ? lv : throw Invalid("links");
        var kind = "";
        if (o.Get("kind") is { } kindNode)
            kind = kindNode is SuperDropJsonString k && SafeByteCount(k.Value) <= SuperDropMessage.Offer.MaxKindBytes ? k.Value : throw Invalid("kind");
        long largest = 0;
        if (o.Get("largest") is { }) largest = TryInt(o, "largest", 0, SuperDropMessage.Offer.MaxSize, out var lg) ? lg : throw Invalid("largest");
        var ticket = o.Get("tkt") is SuperDropJsonString t && SuperDropHex.IsLower(t.Value, 32) ? t.Value : "";
        return new SuperDropMessage.Offer(id, (int)count, (int)folders, size, (int)top, items) { Links = (int)links, Largest = largest, Kind = kind, Ticket = ticket };
    }

    private static int SafeByteCount(string text)
    {
        try { return SuperDropMacRules.Strict.GetByteCount(text); }
        catch (EncoderFallbackException) { return int.MaxValue; }
    }

    private static SuperDropMessage ReadList(SuperDropJsonObject o)
    {
        var id = TransferId(o);
        var part = Int(o, "part", 0, SuperDropPaths.MaxEntries);
        if (o.Get("entries") is not { } raw) throw Missing("entries");
        if (raw is not SuperDropJsonArray list || list.Items.Count == 0 || list.Items.Count > ListPartEntries) throw Invalid("entries");
        var entries = new List<SuperDropEntry>(list.Items.Count);
        foreach (var element in list.Items)
        {
            if (element is not SuperDropJsonObject entry || entry.Get("p") is not SuperDropJsonString path || SafeByteCount(path.Value) > SuperDropPaths.MaxPathBytes)
                throw Invalid("entries");
            var folder = false;
            if (entry.Get("d") is { } flag) folder = flag is SuperDropJsonBool b ? b.Value : throw Invalid("entries");
            if (entry.Get("l") is { } linkNode)
            {
                // a link: its target, no size, no folder flag (§12.3); it may carry dates and small attributes
                if (folder || entry.Get("s") is not null || linkNode is not SuperDropJsonString target || SafeByteCount(target.Value) > SuperDropLinkRules.MaxTargetBytes)
                    throw Invalid("entries");
                SuperDropMacData? linkMac = null;
                if (entry.Get("m") is { } lm) linkMac = SuperDropMacCodec.Decode(lm, false, true) ?? throw Invalid("entries");
                entries.Add(new SuperDropEntry(path.Value, SuperDropEntryKind.Link, 0, target.Value, linkMac));
                continue;
            }
            SuperDropMacData? mac = null;
            if (entry.Get("m") is { } m) mac = SuperDropMacCodec.Decode(m, folder, false) ?? throw Invalid("entries");
            if (folder)
            {
                if (entry.Get("s") is not null) throw Invalid("entries");
                entries.Add(new SuperDropEntry(path.Value, SuperDropEntryKind.Folder, 0, null, mac));
            }
            else
            {
                if (!TryInt(entry, "s", 0, SuperDropMessage.Offer.MaxSize, out var size)) throw Invalid("entries");
                entries.Add(new SuperDropEntry(path.Value, SuperDropEntryKind.File, size, null, mac));
            }
        }
        var last = false;
        if (o.Get("last") is { } lastNode) last = lastNode is SuperDropJsonBool lb ? lb.Value : throw Invalid("last");
        return new SuperDropMessage.ListPart(id, (int)part, entries, last);
    }

    private static SuperDropNamesReport? ReadNames(SuperDropJsonNode? raw)
    {
        if (raw is not SuperDropJsonObject obj || obj.Get("n") is not SuperDropJsonNumber n || !n.TryGetInteger(out var count) || count < 1 || count > SuperDropPaths.MaxEntries)
            return null;
        var changes = new List<SuperDropNameChange>();
        if (obj.Get("list") is SuperDropJsonArray list)
        {
            foreach (var element in list.Items.Take(MaxReported))
            {
                if (element is SuperDropJsonObject item && item.Get("from") is SuperDropJsonString from && item.Get("to") is SuperDropJsonString to
                    && SafeByteCount(from.Value) <= SuperDropPaths.MaxPathBytes && SafeByteCount(to.Value) <= SuperDropPaths.MaxPathBytes)
                    changes.Add(new SuperDropNameChange(from.Value, to.Value));
            }
        }
        return new SuperDropNamesReport((int)count, changes);
    }

    /// <summary>§20.4.3: a <c>near</c> is taken only if it is exactly as said.</summary>
    private static SuperDropMessage ReadNear(SuperDropJsonObject o, int size)
    {
        if (size > SuperDropNearEntry.MaxBytes) throw Invalid("near");
        var epoch = TryInt(o, "e", 0, SuperDropJsonNumber.MaxInteger, out var e) ? e : throw Invalid("e");
        if (o.Get("l") is not SuperDropJsonArray list || list.Items.Count > SuperDropNearEntry.MaxEntries) throw Invalid("l");
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var entries = new List<SuperDropNearEntry>();
        foreach (var item in list.Items)
        {
            if (item is not SuperDropJsonObject entry || entry.Get("id") is not SuperDropJsonString id || id.Value.Length != 35 || !seen.Add(id.Value)
                || entry.Get("d") is not SuperDropJsonNumber d || !d.TryGetDouble(out var metres) || metres < 0.1 || metres > 40.0
                || !TryInt(entry, "n", 1, 65_535, out var samples))
                throw Invalid("l");
            entries.Add(new SuperDropNearEntry(id.Value, metres, (int)samples));
        }
        return new SuperDropMessage.Near((ulong)epoch, entries);
    }

    // MARK: writing

    /// <summary>The JSON text of a message, members in the order the rule book shows them (a reader must not depend on it; the samples do).</summary>
    public static byte[] Encode(SuperDropMessage message) => Encoding.UTF8.GetBytes(EncodeText(message));

    /// <summary>The whole control frame of a message.</summary>
    public static byte[] Frame(SuperDropMessage message) => SuperDropFrame.Control(Encode(message)).Encode();

    public static string EncodeText(SuperDropMessage message)
    {
        string Q(string s) => SuperDropJson.Quote(s);
        var fields = new List<(string, string)>();
        switch (message)
        {
            case SuperDropMessage.Hello h:
                fields.Add(("t", Q("hello")));
                fields.Add(("v", "[" + string.Join(',', h.Versions) + "]"));
                fields.Add(("name", Q(h.Name)));
                fields.Add(("os", Q(h.Os)));
                if (h.AppVersion is { } av) fields.Add(("av", Q(av)));
                if (h.OldestVersion > 1) fields.Add(("vmin", h.OldestVersion.ToString(CultureInfo.InvariantCulture)));
                if (h.CanResume) fields.Add(("resume", "1"));
                if (h.CanPair) fields.Add(("pair", "1"));
                if (h.Lines > 1) fields.Add(("lines", Math.Min(4, h.Lines).ToString(CultureInfo.InvariantCulture)));
                if (h.Signal.SignalLine) fields.Add(("sig", "1"));
                if (h.Signal.Key is { Length: 32 } key) fields.Add(("sk", Q(Convert.ToHexStringLower(key))));
                if (h.Signal is { Epoch: { } epoch, Tokens.Count: 2 } sig)
                {
                    fields.Add(("be", epoch.ToString(CultureInfo.InvariantCulture)));
                    fields.Add(("bt", "[" + string.Join(',', sig.Tokens.Select(Q)) + "]"));
                }
                break;
            case SuperDropMessage.Offer o:
                fields.Add(("t", Q("offer")));
                fields.Add(("id", Q(o.Id)));
                fields.Add(("count", o.Count.ToString(CultureInfo.InvariantCulture)));
                fields.Add(("folders", o.Folders.ToString(CultureInfo.InvariantCulture)));
                fields.Add(("size", o.Size.ToString(CultureInfo.InvariantCulture)));
                fields.Add(("top", o.Top.ToString(CultureInfo.InvariantCulture)));
                fields.Add(("items", "[" + string.Join(',', o.Items.Select(i => "{\"name\":" + Q(i.Name) + (i.IsFolder ? ",\"folder\":true}" : "}"))) + "]"));
                if (o.Links > 0) fields.Add(("links", o.Links.ToString(CultureInfo.InvariantCulture)));
                if (o.Largest > 0) fields.Add(("largest", o.Largest.ToString(CultureInfo.InvariantCulture)));
                if (o.Kind.Length > 0) fields.Add(("kind", Q(o.Kind)));
                if (o.Ticket.Length > 0) fields.Add(("tkt", Q(o.Ticket)));
                break;
            case SuperDropMessage.ListPart l:
                fields.Add(("t", Q("list")));
                fields.Add(("id", Q(l.Id)));
                fields.Add(("part", l.Part.ToString(CultureInfo.InvariantCulture)));
                fields.Add(("entries", "[" + string.Join(',', l.Entries.Select(EntryJson)) + "]"));
                if (l.Last) fields.Add(("last", "true"));
                break;
            case SuperDropMessage.Accept a:
                fields.Add(("t", Q("accept"))); fields.Add(("id", Q(a.Id)));
                if (a.Token is { } at) fields.Add(("tok", Q(at)));
                break;
            case SuperDropMessage.Join j: fields.Add(("t", Q("join"))); fields.Add(("id", Q(j.Id))); fields.Add(("tok", Q(j.Token))); break;
            case SuperDropMessage.Joined jd: fields.Add(("t", Q("joined"))); fields.Add(("id", Q(jd.Id))); break;
            case SuperDropMessage.Decline d:
                fields.Add(("t", Q("decline"))); fields.Add(("id", Q(d.Id)));
                if (d.Reason is { } reason) fields.Add(("reason", Q(reason.ToString().ToLowerInvariant())));
                if (d.Reason == SuperDropDeclineReason.Size && d.Max is { } max) fields.Add(("max", max.ToString(CultureInfo.InvariantCulture)));
                if (d.Reason == SuperDropDeclineReason.Busy && d.Wait is { } wait) fields.Add(("wait", wait.ToString(CultureInfo.InvariantCulture)));
                break;
            case SuperDropMessage.Cancel c:
                fields.Add(("t", Q("cancel"))); fields.Add(("id", Q(c.Id)));
                if (c.Reason is { } cr) fields.Add(("reason", Q(cr.ToString().ToLowerInvariant())));
                break;
            case SuperDropMessage.File f:
                fields.Add(("t", Q("file"))); fields.Add(("id", Q(f.Id))); fields.Add(("i", f.Index.ToString(CultureInfo.InvariantCulture)));
                if (f.At > 0) fields.Add(("at", f.At.ToString(CultureInfo.InvariantCulture)));
                break;
            case SuperDropMessage.FileEnd fe:
                fields.Add(("t", Q("fileend"))); fields.Add(("id", Q(fe.Id))); fields.Add(("i", fe.Index.ToString(CultureInfo.InvariantCulture))); fields.Add(("sha256", Q(fe.Sha256)));
                break;
            case SuperDropMessage.Done dn: fields.Add(("t", Q("done"))); fields.Add(("id", Q(dn.Id))); break;
            case SuperDropMessage.Saved s:
                fields.Add(("t", Q("saved"))); fields.Add(("id", Q(s.Id)));
                if (s.Names is { Count: > 0 } names)
                {
                    // the frame holds 64 KiB: the list stops before it would not fit (the count still says how many there were)
                    var rows = new List<string>();
                    var bytes = 0;
                    foreach (var change in names.Changes.Take(MaxReported))
                    {
                        var row = "{\"from\":" + Q(change.From) + ",\"to\":" + Q(change.To) + "}";
                        var rowBytes = Encoding.UTF8.GetByteCount(row);
                        if (bytes + rowBytes > ReportBytes) break;
                        bytes += rowBytes + 1;
                        rows.Add(row);
                    }
                    fields.Add(("names", "{\"n\":" + names.Count.ToString(CultureInfo.InvariantCulture) + ",\"list\":[" + string.Join(',', rows) + "]}"));
                }
                break;
            case SuperDropMessage.Error e:
                fields.Add(("t", Q("error"))); fields.Add(("code", Q(e.Code)));
                if (e.Id is { } eid) fields.Add(("id", Q(eid)));
                if (e.Index is { } index) fields.Add(("index", index.ToString(CultureInfo.InvariantCulture)));
                if (e.Wait is { } ew && ew is >= 1 and <= 86_400) fields.Add(("wait", ew.ToString(CultureInfo.InvariantCulture)));
                break;
            case SuperDropMessage.Ping: fields.Add(("t", Q("ping"))); break;
            case SuperDropMessage.Resume r: fields.Add(("t", Q("resume"))); fields.Add(("id", Q(r.Id))); break;
            case SuperDropMessage.Have hv:
                fields.Add(("t", Q("have"))); fields.Add(("id", Q(hv.Id)));
                fields.Add(("next", hv.Next.ToString(CultureInfo.InvariantCulture))); fields.Add(("at", hv.At.ToString(CultureInfo.InvariantCulture)));
                break;
            case SuperDropMessage.Change ch:
                fields.Add(("t", Q("change"))); fields.Add(("id", Q(ch.Id)));
                fields.Add(("files", "[" + string.Join(',', ch.Files.Select(x => "{\"i\":" + x.Index + ",\"s\":" + x.Size + "}")) + "]"));
                break;
            case SuperDropMessage.Go g:
                fields.Add(("t", Q("go"))); fields.Add(("id", Q(g.Id)));
                if (g.Token is { } gt) fields.Add(("tok", Q(gt)));
                if (g.Skip.Count > 0)
                {
                    var rows = g.Skip.Select(k => "{\"i\":" + k.Index + ",\"reason\":" + Q(k.Reason.ToString().ToLowerInvariant())
                        + (k.Reason == SuperDropDeclineReason.Size && k.Max is { } km ? ",\"max\":" + km : "") + "}");
                    fields.Add(("skip", "[" + string.Join(',', rows) + "]"));
                }
                break;
            case SuperDropMessage.Pair p:
                fields.Add(("t", Q("pair"))); fields.Add(("commit", Q(p.Commit)));
                if (p.Alone) fields.Add(("alone", "true"));
                break;
            case SuperDropMessage.PairNonce pn: fields.Add(("t", Q("pairnonce"))); fields.Add(("n", Q(pn.Nonce))); break;
            case SuperDropMessage.PairOpen po: fields.Add(("t", Q("pairopen"))); fields.Add(("n", Q(po.Nonce))); break;
            case SuperDropMessage.PairMatch pm: fields.Add(("t", Q("pairmatch"))); fields.Add(("ok", pm.Ok ? "true" : "false")); break;
            case SuperDropMessage.PairWant: fields.Add(("t", Q("pairwant"))); break;
            case SuperDropMessage.Near n:
            {
                var rows = n.Entries.Select(x => "{\"id\":" + Q(x.Id) + ",\"d\":" + x.Metres.ToString("F1", CultureInfo.InvariantCulture) + ",\"n\":" + x.Samples + "}");
                fields.Add(("t", Q("near"))); fields.Add(("e", n.Epoch.ToString(CultureInfo.InvariantCulture))); fields.Add(("l", "[" + string.Join(',', rows) + "]"));
                break;
            }
            default: throw new ArgumentException("Not a message of the wire.", nameof(message));
        }
        return "{" + string.Join(',', fields.Select(f => Q(f.Item1) + ":" + f.Item2)) + "}";
    }

    /// <summary>One list entry as JSON (§9.10, §12.1).</summary>
    public static string EntryJson(SuperDropEntry entry)
    {
        var mac = entry.Mac is { } m ? ",\"m\":" + SuperDropMacCodec.Json(m) : "";
        var path = SuperDropJson.Quote(entry.Path);
        return entry.Kind switch
        {
            SuperDropEntryKind.Link => "{\"p\":" + path + ",\"l\":" + SuperDropJson.Quote(entry.LinkTarget ?? "") + mac + "}",
            SuperDropEntryKind.Folder => "{\"p\":" + path + ",\"d\":true" + mac + "}",
            _ => "{\"p\":" + path + ",\"s\":" + entry.Size.ToString(CultureInfo.InvariantCulture) + mac + "}",
        };
    }

    /// <summary>
    /// The parts of a list (§9.3 rule 2): each at most <see cref="ListPartBytes"/> of JSON and <see cref="ListPartEntries"/> entries, numbered from 0, the last
    /// carrying <c>last</c>. An entry whose own JSON is bigger than a part is the caller's bug (the caps of §12.5 keep it under 22 KiB).
    /// </summary>
    public static IReadOnlyList<SuperDropMessage.ListPart> SplitList(string id, IReadOnlyList<SuperDropEntry> entries)
    {
        var parts = new List<List<SuperDropEntry>>();
        var current = new List<SuperDropEntry>();
        var bytes = 0;
        foreach (var entry in entries)
        {
            var size = Encoding.UTF8.GetByteCount(EntryJson(entry)) + 1;
            if (current.Count > 0 && (bytes + size > ListPartBytes || current.Count >= ListPartEntries))
            {
                parts.Add(current);
                current = [];
                bytes = 0;
            }
            current.Add(entry);
            bytes += size;
        }
        parts.Add(current);
        return parts.Select((p, i) => new SuperDropMessage.ListPart(id, i, p, i == parts.Count - 1)).ToList();
    }

    /// <summary><c>{"t":"error","code":"busy"[,"wait":N]}</c> — the answer to a computer that must not be told anything (§14.7, §19.4).</summary>
    public static byte[] EncodeBusy(int? wait) => Encode(new SuperDropMessage.Error("busy", null, null, wait));
}

/// <summary>Odds and ends of text the wire shares.</summary>
public static class SuperDropWireText
{
    /// <summary>A transfer id: 32 lower-case hex digits, from the random source handed in.</summary>
    public static string NewTransferId(ISuperDropRandom random)
    {
        var bytes = new byte[16];
        random.Fill(bytes);
        return Convert.ToHexStringLower(bytes);
    }

    internal static string AsciiLower(string text)
    {
        var chars = text.ToCharArray();
        for (var i = 0; i < chars.Length; i++) if (chars[i] is >= 'A' and <= 'Z') chars[i] = (char)(chars[i] + 32);
        return new string(chars);
    }

    /// <summary>§2.1: 1 to 16 characters, digits and dots, starting and ending with a digit, never two dots in a row.</summary>
    internal static string? ValidAppVersion(string text)
    {
        if (text.Length is < 1 or > 16) return null;
        if (text[0] == '.' || text[^1] == '.') return null;
        for (var i = 0; i < text.Length; i++)
        {
            if (text[i] is not (>= '0' and <= '9' or '.')) return null;
            if (i > 0 && text[i] == '.' && text[i - 1] == '.') return null;
        }
        return text;
    }

    /// <summary>A computer's own name from a hello (§2.2): controls and bidirectional overrides removed, white space trimmed, cut to 63 bytes on a scalar boundary.</summary>
    public static string HelloName(string raw)
    {
        var sb = new StringBuilder();
        foreach (var rune in raw.EnumerateRunes())
        {
            var v = rune.Value;
            if (v < 0x20 || (v >= 0x7F && v <= 0x9F) || (v >= 0x202A && v <= 0x202E) || (v >= 0x2066 && v <= 0x2069)) continue;
            sb.Append(rune.ToString());
        }
        var cleaned = Trim(sb.ToString());
        if (cleaned.Length == 0) return "";
        var cut = new StringBuilder();
        var bytes = 0;
        foreach (var rune in cleaned.EnumerateRunes())
        {
            var n = rune.Utf8SequenceLength;
            if (bytes + n > 63) break;
            cut.Append(rune.ToString());
            bytes += n;
        }
        return Trim(cut.ToString());
    }

    private static string Trim(string text)
    {
        var start = 0;
        var end = text.Length;
        while (start < end && char.IsWhiteSpace(text[start])) start++;
        while (end > start && char.IsWhiteSpace(text[end - 1])) end--;
        return text[start..end];
    }
}

public static class SuperDropHex
{
    /// <summary>Exactly <paramref name="length"/> digits of <c>0-9a-f</c> (lower case only: every app writes and compares the same text).</summary>
    public static bool IsLower(string text, int length)
    {
        if (text.Length != length) return false;
        foreach (var c in text) if (!(c is >= '0' and <= '9' or >= 'a' and <= 'f')) return false;
        return true;
    }
}

/// <summary>The randomness the pure rules need, handed in (a test hands in a fixed one).</summary>
public interface ISuperDropRandom
{
    void Fill(Span<byte> bytes);
}

public sealed class SuperDropSystemRandom : ISuperDropRandom
{
    public static readonly SuperDropSystemRandom Instance = new();
    public void Fill(Span<byte> bytes) => System.Security.Cryptography.RandomNumberGenerator.Fill(bytes);
}
