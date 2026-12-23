using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>The three choices (§16.1), made for one network.</summary>
public enum SuperDropVisibility { Everyone, Trusted, Nobody }

public static class SuperDropVisibilities
{
    /// <summary>The hello this mode announces (§16.2); null = nothing is announced at all.</summary>
    public static SuperDropWireVisibility? Wire(this SuperDropVisibility mode) => mode switch
    {
        SuperDropVisibility.Everyone => SuperDropWireVisibility.Everyone,
        SuperDropVisibility.Trusted => SuperDropWireVisibility.TrustedOnly,
        _ => null,
    };

    /// <summary>What the map says under this computer's own node.</summary>
    public static string StateText(this SuperDropVisibility mode) => mode switch
    {
        SuperDropVisibility.Everyone => "Visible to everyone",
        SuperDropVisibility.Trusted => "Only computers you trust",
        _ => "Hidden",
    };

    /// <summary>The word of the choice in a menu.</summary>
    public static string ChoiceText(this SuperDropVisibility mode) => mode switch
    {
        SuperDropVisibility.Everyone => "Everyone here",
        SuperDropVisibility.Trusted => "Only computers I trust",
        _ => "Nobody",
    };

    /// <summary>0 = shows least. The most restrictive wins when the computer is on several networks (§16.5).</summary>
    public static int Openness(this SuperDropVisibility mode) => mode switch
    {
        SuperDropVisibility.Nobody => 0,
        SuperDropVisibility.Trusted => 1,
        _ => 2,
    };

    public static string Token(this SuperDropVisibility mode) => mode.ToString().ToLowerInvariant();

    public static SuperDropVisibility? FromToken(string? token) => token switch
    {
        "everyone" => SuperDropVisibility.Everyone,
        "trusted" => SuperDropVisibility.Trusted,
        "nobody" => SuperDropVisibility.Nobody,
        _ => null,
    };
}

/// <summary>What a reader does with a hello it found (§16.3).</summary>
public static class SuperDropReader
{
    /// <summary>
    /// The hello to draw, or null = do not draw this computer. A computer that shows itself to trusted computers only is drawn only if this computer
    /// trusts its ID, and then under the name stored when it was trusted. Anybody else is drawn as before (a blocked one too: blocking is not hiding).
    /// </summary>
    public static SuperDropHello? Shown(SuperDropHello hello, SuperDropTrustBook trust)
    {
        if (hello.Visibility != SuperDropWireVisibility.TrustedOnly) return hello;
        if (trust.TrustedEntry(hello.Id) is not { } entry) return null;
        return hello with { Name = entry.Name.Length == 0 ? SuperDropName.Fallback(hello.Id) : entry.Name };
    }
}

/// <summary>
/// Whether this computer lets a computer's question (or pairing request, or resume) in at all (§16.4). A refusal is the stranger limit's answer, so
/// nobody learns the mode from it.
/// </summary>
public static class SuperDropVisibilityGate
{
    public const int RefusalWaitSeconds = SuperDropStrangerLimits.WindowSeconds;

    public static bool Allows(SuperDropVisibility mode, SuperDropId peer, SuperDropTrustBook trust) => mode switch
    {
        SuperDropVisibility.Everyone => true,
        SuperDropVisibility.Trusted => trust.IsTrusted(peer),
        _ => false,
    };
}

/// <summary>"Accept without asking" (§16.7): only for a trusted computer the person switched it on for, and only by the ID the TLS handshake proved.</summary>
public static class SuperDropAutoAccept
{
    public static bool Applies(SuperDropId provenPeer, SuperDropTrustBook trust) =>
        !trust.IsBlocked(provenPeer) && trust.TrustedEntry(provenPeer)?.AcceptWithoutAsking == true;
}

// ---------------------------------------------------------------- networks

/// <summary>What is known about one network service's router, read by the host (§16.5).</summary>
public sealed record SuperDropNetworkInputs(string? GatewayIPv4 = null, string? GatewayMac = null, bool IsWired = false, IReadOnlyList<string>? Addresses = null)
{
    public IReadOnlyList<string> AddressList => Addresses ?? [];

    /// <summary><c>6:44:97:ef:48:58</c> becomes <c>06:44:97:ef:48:58</c>; null for anything that is not six hex pairs.</summary>
    public static string? NormalizedMac(string mac)
    {
        var parts = mac.Split(':');
        if (parts.Length != 6 || parts.Any(p => p.Length is < 1 or > 2 || !p.All(Uri.IsHexDigit))) return null;
        return string.Join(':', parts.Select(p => p.Length == 1 ? "0" + p.ToLowerInvariant() : p.ToLowerInvariant()));
    }
}

/// <summary>What one network service comes to (§16.5): told, pending, or unknown.</summary>
public readonly record struct SuperDropNetworkLink(string? Fingerprint, bool IsPending = false)
{
    public static readonly SuperDropNetworkLink Unknown = new(null);
    public static readonly SuperDropNetworkLink Pending = new(null, true);
}

/// <summary>A link plus what Windows says about it: its network category (§16.5, Windows).</summary>
public readonly record struct SuperDropWindowsLink(SuperDropNetworkLink Link, bool? IsPublic)
{
    /// <summary>A category that cannot be read counts as Public.</summary>
    public bool CountsAsPublic => IsPublic ?? true;
}

/// <summary>How long a "not known yet" reading may stay quiet before it counts as unknown (§16.5).</summary>
public sealed class SuperDropPendingTracker
{
    public const double LimitSeconds = 30, RetrySeconds = 2;
    public DateTimeOffset? Since { get; private set; }

    public bool Expired(DateTimeOffset now) => Since is { } s && (now - s).TotalSeconds >= LimitSeconds;

    /// <summary>A reading that is not pending starts the count again.</summary>
    public void Note(bool pending, DateTimeOffset now)
    {
        if (pending) Since ??= now; else Since = null;
    }
}

public static class SuperDropNetworkFingerprint
{
    private static string Hash(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text))[..16]).ToLowerInvariant();

    /// <summary>The link of one service (§16.5).</summary>
    public static SuperDropNetworkLink Link(SuperDropNetworkInputs inputs)
    {
        if (inputs.GatewayIPv4 is { } ip)
        {
            if (Make(inputs) is { } fp) return new(fp);
            return IsIPv4(ip) && inputs.GatewayMac is null ? SuperDropNetworkLink.Pending : SuperDropNetworkLink.Unknown;
        }
        var addresses = inputs.AddressList;
        if (!inputs.IsWired || addresses.Count == 0 || !addresses.All(IsIPv4)) return SuperDropNetworkLink.Unknown;
        var kind = addresses.All(a => a.StartsWith("169.254.", StringComparison.Ordinal)) ? "selfassigned" : "local";
        return new(Hash($"sd-net-1|link|wired|{kind}"));
    }

    /// <summary>The first 16 bytes of SHA-256 over <c>sd-net-1|&lt;router MAC&gt;|&lt;router IPv4&gt;</c>, 32 lower-case hex digits; null when the network cannot be told.</summary>
    public static string? Make(SuperDropNetworkInputs inputs)
    {
        if (inputs.GatewayIPv4 is not { } ip || !IsIPv4(ip)) return null;
        if (inputs.GatewayMac is not { } raw || SuperDropNetworkInputs.NormalizedMac(raw) is not { } mac || !IsUsable(mac)) return null;
        return Hash($"sd-net-1|{mac}|{ip}");
    }

    public static bool IsIPv4(string text)
    {
        var parts = text.Split('.');
        if (parts.Length != 4) return false;
        foreach (var p in parts)
            if (p.Length is 0 or > 3 || !p.All(c => c is >= '0' and <= '9') || int.Parse(p) > 255) return false;
        return text != "0.0.0.0";
    }

    private static bool IsUsable(string mac)
    {
        var parts = mac.Split(':');
        if (parts.Length != 6 || parts.Any(p => p.Length != 2 || !p.All(Uri.IsHexDigit))) return false;
        var distinct = parts.Distinct().ToList();
        return !(distinct.Count == 1 && (distinct[0] == "00" || distinct[0] == "ff"));
    }

    /// <summary>Whether a text is a fingerprint this version makes (32 lower-case hex digits).</summary>
    public static bool IsFingerprint(string text) => text.Length == 32 && text.All(c => c is >= '0' and <= '9' or >= 'a' and <= 'f');
}

/// <summary>One network this computer has seen and what the person chose there (§16.5).</summary>
public sealed record SuperDropNetworkChoice(string Fingerprint, SuperDropVisibility Mode, DateTimeOffset LastSeen);

/// <summary>What is known about the network this computer is on now.</summary>
public readonly record struct SuperDropVisibilityState(SuperDropVisibility Mode, bool IsNew, bool IsPending = false, bool HiddenByPublicNetwork = false)
{
    /// <summary>What the map says when this PC is hidden only because Windows calls the network Public (the choice is right there).</summary>
    public const string HiddenByPublicText = "Hidden: this network is set to Public in Windows";
}

/// <summary>
/// The short list of networks (§16.5): at most 32, the one used longest ago goes first. A damaged entry is dropped, a damaged file is an empty list
/// (every network is then new: it asks again, it never guesses a wider choice).
/// </summary>
public sealed class SuperDropNetworkBook
{
    public const int MaxNetworks = 32;
    private List<SuperDropNetworkChoice> _networks = [];

    public IReadOnlyList<SuperDropNetworkChoice> Networks => _networks;

    public SuperDropNetworkChoice? Choice(string? fingerprint) => fingerprint is null ? null : _networks.FirstOrDefault(n => n.Fingerprint == fingerprint);

    /// <summary>The mode on one fingerprint. Unknown and unreadable networks are "Nobody", asked. <paramref name="unlisted"/> is what an unlisted network starts as.</summary>
    public SuperDropVisibilityState State(string? fingerprint, SuperDropVisibility unlisted = SuperDropVisibility.Nobody)
    {
        if (Choice(fingerprint) is { } c) return new(c.Mode, false);
        return new(unlisted, unlisted == SuperDropVisibility.Nobody);
    }

    /// <summary>
    /// The state on every network at once (§16.5): each is looked at on its own and the most restrictive mode rules; the person is asked while any is
    /// unanswered; a pending link shows nothing and asks nothing yet. No network at all = nothing to be visible on.
    /// </summary>
    public SuperDropVisibilityState State(IReadOnlyList<SuperDropNetworkLink> links, SuperDropVisibility unlisted = SuperDropVisibility.Nobody,
        SuperDropVisibility? unknownChoice = null, bool pendingExpired = false)
    {
        if (links.Count == 0) return new(SuperDropVisibility.Nobody, false);
        var mode = SuperDropVisibility.Everyone;
        bool isNew = false, isPending = false;
        foreach (var link in links)
        {
            SuperDropVisibilityState one;
            if (link.IsPending && !pendingExpired)
            {
                one = new(SuperDropVisibility.Nobody, false, true);
                isPending = true;
            }
            else if (link.Fingerprint is { } fp) one = State(fp, unlisted);
            else if (unknownChoice is { } u) one = new(u, false);
            else one = new(unlisted, unlisted == SuperDropVisibility.Nobody);
            if (one.Mode.Openness() < mode.Openness()) mode = one.Mode;
            if (one.IsNew) isNew = true;
        }
        return new(mode, isNew, isPending);
    }

    /// <summary>
    /// Windows (§16.5): each connection follows its network category unless the person chose for that network. Public (or a category that cannot be read) is Nobody,
    /// Private is Everyone here; nobody is asked. Several connections: the most restrictive wins; no connection is Nobody.
    /// </summary>
    public SuperDropVisibilityState StateForWindows(IReadOnlyList<SuperDropWindowsLink> links, SuperDropVisibility? unknownChoice = null, bool pendingExpired = false)
    {
        if (links.Count == 0) return new(SuperDropVisibility.Nobody, false);
        var mode = SuperDropVisibility.Everyone;
        var isPending = false;
        var byCategory = false; // the link that decides the mode got it from Windows' category, not from the person
        foreach (var item in links)
        {
            SuperDropVisibility one;
            var fromCategory = false;
            if (item.Link.IsPending && !pendingExpired) { one = SuperDropVisibility.Nobody; isPending = true; }
            else if (Choice(item.Link.Fingerprint) is { } c) one = c.Mode;
            else if (item.Link.Fingerprint is null && unknownChoice is { } u) one = u;
            else { one = item.CountsAsPublic ? SuperDropVisibility.Nobody : SuperDropVisibility.Everyone; fromCategory = item.CountsAsPublic; }
            if (one.Openness() < mode.Openness()) { mode = one; byCategory = fromCategory; }
            else if (one.Openness() == mode.Openness() && !fromCategory) byCategory = false;
        }
        return new(mode, false, isPending, byCategory && mode == SuperDropVisibility.Nobody);
    }

    /// <summary>Remembers the person's choice for this network. No fingerprint = nothing to remember it by.</summary>
    public void Set(SuperDropVisibility mode, string? fingerprint, DateTimeOffset now)
    {
        if (fingerprint is null || !SuperDropNetworkFingerprint.IsFingerprint(fingerprint)) return;
        var i = _networks.FindIndex(n => n.Fingerprint == fingerprint);
        if (i >= 0) _networks[i] = _networks[i] with { Mode = mode, LastSeen = now };
        else _networks.Add(new(fingerprint, mode, now));
        Normalize();
    }

    /// <summary>The computer is on this network now: keeps a used network from being forgotten. True when something changed.</summary>
    public bool Touch(string? fingerprint, DateTimeOffset now, TimeSpan? minimumGap = null)
    {
        var gap = minimumGap ?? TimeSpan.FromHours(1);
        var i = fingerprint is null ? -1 : _networks.FindIndex(n => n.Fingerprint == fingerprint);
        if (i < 0 || now - _networks[i].LastSeen < gap) return false;
        _networks[i] = _networks[i] with { LastSeen = now };
        return true;
    }

    private void Normalize()
    {
        var seen = new HashSet<string>();
        _networks = _networks.Where(n => SuperDropNetworkFingerprint.IsFingerprint(n.Fingerprint) && seen.Add(n.Fingerprint)).ToList();
        if (_networks.Count > MaxNetworks) _networks = _networks.OrderByDescending(n => n.LastSeen).Take(MaxNetworks).ToList();
    }

    public string ToJson() => SuperDropStoreJson.Write(w =>
    {
        w.WriteStartObject();
        w.WriteStartArray("networks");
        foreach (var n in _networks)
        {
            w.WriteStartObject();
            w.WriteString("fingerprint", n.Fingerprint);
            w.WriteString("mode", n.Mode.Token());
            w.WriteNumber("lastSeen", SuperDropStoreJson.ToSeconds(n.LastSeen));
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WriteEndObject();
    });

    /// <summary>Lenient: a damaged entry is dropped, a damaged file is an empty list. Never throws.</summary>
    public static SuperDropNetworkBook FromJson(string? json)
    {
        var book = new SuperDropNetworkBook();
        var root = SuperDropStoreJson.Parse(json, out var doc);
        using (doc)
        {
            if (root is not { ValueKind: JsonValueKind.Object } obj || !obj.TryGetProperty("networks", out var arr) || arr.ValueKind != JsonValueKind.Array) return book;
            foreach (var item in arr.EnumerateArray())
            {
                if (SuperDropStoreJson.Str(item, "fingerprint") is not { } fp) continue;
                if (SuperDropVisibilities.FromToken(SuperDropStoreJson.Str(item, "mode")) is not { } mode) continue;
                book._networks.Add(new(fp, mode, SuperDropStoreJson.Seconds(SuperDropStoreJson.Num(item, "lastSeen"))));
            }
            book.Normalize();
        }
        return book;
    }
}

/// <summary>Where the list lives (name <c>superdrop-visibility</c>). The app writes it; the login helper only reads.</summary>
public sealed class SuperDropVisibilityStore
{
    public const string Name = "superdrop-visibility";
    private readonly ISuperDropJsonFiles _files;
    public bool ReadOnly { get; }

    public SuperDropVisibilityStore(ISuperDropJsonFiles files, bool readOnly = false)
    {
        _files = files;
        ReadOnly = readOnly;
    }

    public SuperDropNetworkBook Book() => SuperDropNetworkBook.FromJson(_files.Read(Name));

    public SuperDropNetworkBook Update(Action<SuperDropNetworkBook> change)
    {
        var book = Book();
        if (ReadOnly) return book;
        var before = book.ToJson();
        change(book);
        if (book.ToJson() != before) _files.Write(Name, book.ToJson());
        return book;
    }
}
