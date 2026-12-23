using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>A computer the person added by typing its address (§19.4). Kept on this computer only, never sent anywhere.</summary>
public sealed record SuperDropTypedEntry
{
    public SuperDropId Id { get; init; } = null!;
    public string Name { get; init; } = "";
    public string OS { get; init; } = "win";
    public string? Model { get; init; }
    /// <summary>The address as typed (<c>host</c> or <c>host:port</c>), parsed again whenever it is used.</summary>
    public string Address { get; init; } = "";
    public DateTimeOffset LastSeen { get; init; }
    public string? AppVersion { get; init; }
    /// <summary>The fingerprints of the networks it answered on (at most 8). A quiet retry runs only on one of them; none = never retried by itself.</summary>
    public IReadOnlyList<string> Networks { get; init; } = [];

    public static IReadOnlyList<string> CleanNetworks(IEnumerable<string> networks)
    {
        var seen = new HashSet<string>();
        return networks.Where(n => SuperDropNetworkFingerprint.IsFingerprint(n) && seen.Add(n)).Take(8).ToList();
    }
}

/// <summary>The remembered computers, by ID (§19.4): at most 32; the one heard from longest ago goes first.</summary>
public sealed class SuperDropTypedBook
{
    public const int MaxEntries = 32;
    private List<SuperDropTypedEntry> _entries = [];

    public IReadOnlyList<SuperDropTypedEntry> Entries => _entries;
    public SuperDropTypedEntry? Entry(SuperDropId id) => _entries.FirstOrDefault(e => e.Id == id);

    /// <summary>The computer answered at an address: it is remembered (or updated, keeping the newer <c>LastSeen</c>).</summary>
    public void Remember(SuperDropTypedEntry entry)
    {
        entry = entry with { Networks = SuperDropTypedEntry.CleanNetworks(entry.Networks) };
        var i = _entries.FindIndex(e => e.Id == entry.Id);
        if (i >= 0) _entries[i] = _entries[i].LastSeen > entry.LastSeen ? entry with { LastSeen = _entries[i].LastSeen } : entry;
        else _entries.Add(entry);
        Bound();
    }

    /// <summary>A computer found by browsing answered: its LastSeen is brought up to date (only a remembered one).</summary>
    public void NoteSeen(SuperDropId id, DateTimeOffset at)
    {
        var i = _entries.FindIndex(e => e.Id == id);
        if (i >= 0 && at > _entries[i].LastSeen) _entries[i] = _entries[i] with { LastSeen = at };
    }

    public void Forget(SuperDropId id) => _entries.RemoveAll(e => e.Id == id);

    private void Bound()
    {
        if (_entries.Count <= MaxEntries) return;
        var keep = _entries.Select((e, i) => (e, i)).OrderByDescending(x => x.e.LastSeen).ThenByDescending(x => x.i).Take(MaxEntries).Select(x => x.i).Order().ToList();
        _entries = keep.Select(i => _entries[i]).ToList();
    }

    public string ToJson() => SuperDropStoreJson.Write(w =>
    {
        w.WriteStartObject();
        w.WriteStartArray("entries");
        foreach (var e in _entries)
        {
            w.WriteStartObject();
            w.WriteString("id", e.Id.Text);
            w.WriteString("name", e.Name);
            w.WriteString("os", e.OS);
            if (e.Model is not null) w.WriteString("model", e.Model);
            w.WriteString("address", e.Address);
            w.WriteNumber("lastSeen", SuperDropStoreJson.ToSeconds(e.LastSeen));
            if (e.AppVersion is not null) w.WriteString("appVersion", e.AppVersion);
            if (e.Networks.Count > 0)
            {
                w.WriteStartArray("networks");
                foreach (var n in e.Networks) w.WriteStringValue(n);
                w.WriteEndArray();
            }
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WriteEndObject();
    });

    /// <summary>Lenient: a damaged entry is dropped, a damaged file is no computers at all. Never throws.</summary>
    public static SuperDropTypedBook FromJson(string? json)
    {
        var book = new SuperDropTypedBook();
        var root = SuperDropStoreJson.Parse(json, out var doc);
        using (doc)
        {
            if (root is not { ValueKind: JsonValueKind.Object } obj || !obj.TryGetProperty("entries", out var arr) || arr.ValueKind != JsonValueKind.Array) return book;
            var seen = new HashSet<SuperDropId>();
            foreach (var item in arr.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                if (!SuperDropId.TryParse(SuperDropStoreJson.Str(item, "id"), out var id)) continue;
                var address = SuperDropStoreJson.Str(item, "address");
                if (SuperDropTypedAddress.Parse(address) is null || !seen.Add(id!)) continue;
                var os = SuperDropStoreJson.Str(item, "os");
                var networks = new List<string>();
                if (item.TryGetProperty("networks", out var nets) && nets.ValueKind == JsonValueKind.Array)
                    networks.AddRange(nets.EnumerateArray().Where(n => n.ValueKind == JsonValueKind.String).Select(n => n.GetString()!));
                book._entries.Add(new SuperDropTypedEntry
                {
                    Id = id!,
                    Name = SuperDropName.Clean(SuperDropStoreJson.Str(item, "name") ?? ""),
                    OS = os is { Length: > 0 } && System.Text.Encoding.UTF8.GetByteCount(os) <= 16 ? os : "win",
                    Model = SuperDropName.Model(SuperDropStoreJson.Str(item, "model")),
                    Address = address!,
                    LastSeen = SuperDropStoreJson.Seconds(SuperDropStoreJson.Num(item, "lastSeen")),
                    AppVersion = SuperDropStoreJson.Str(item, "appVersion") is { } av ? SuperDropAppVersion.Valid(av) : null,
                    Networks = SuperDropTypedEntry.CleanNetworks(networks),
                });
            }
            book.Bound();
        }
        return book;
    }
}

/// <summary>Where the list lives (<c>superdrop-typed</c>). Only the app writes it.</summary>
public sealed class SuperDropTypedStore
{
    public const string Name = "superdrop-typed";
    private readonly ISuperDropJsonFiles _files;

    public SuperDropTypedStore(ISuperDropJsonFiles files) => _files = files;

    public SuperDropTypedBook Book() => SuperDropTypedBook.FromJson(_files.Read(Name));

    public SuperDropTypedBook Update(Action<SuperDropTypedBook> change)
    {
        var book = Book();
        var before = book.ToJson();
        change(book);
        if (book.ToJson() != before) _files.Write(Name, book.ToJson());
        return book;
    }
}

/// <summary>
/// Whether a remembered computer may be tried again quietly now (§19.4). A retry shows this computer's certificate to whatever answers at that address, so it
/// follows what this computer shows of itself: Nobody = none; trusted only = only a trusted computer; and only on a network the computer answered on.
/// </summary>
public static class SuperDropTypedRetry
{
    public static bool MayRetry(SuperDropTypedEntry entry, SuperDropVisibility mode, bool entryIsTrusted, IReadOnlyCollection<string> currentNetworks)
    {
        switch (mode)
        {
            case SuperDropVisibility.Nobody: return false;
            case SuperDropVisibility.Trusted when !entryIsTrusted: return false;
        }
        return entry.Networks.Any(currentNetworks.Contains);
    }
}
