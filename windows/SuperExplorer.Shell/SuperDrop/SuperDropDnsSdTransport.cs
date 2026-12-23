using System.Net;
using System.Text;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// DNS-SD through the system's own DNS client (<c>windns.h</c>), service type <c>_sxnearby._tcp</c> in <c>local.</c> (§1).
/// <para>
/// <b>Announcing.</b> The hello goes out as TXT; the SRV host is exactly this PC's own <c>&lt;hostname&gt;.local</c>. Measured on this PC: a registration on "every interface" publishes an A record
/// for each of the PC's addresses, the Hyper-V ones included, and a Mac that resolves by A record may then try an address nobody can reach. So the service is registered once per road
/// adapter (Wi-Fi, a real cable), each with that adapter's own IPv4 address.
/// </para>
/// <para>
/// <b>Browsing.</b> One browse answer already carries the PTR with the SRV, TXT, A and AAAA records of the instance (measured: every answer, 60 of 60), so a service is built from it at once:
/// its addresses are judged by the network they are on (a virtual switch's address is no road; an address of Wi-Fi or a cable is) and no separate resolve is needed. Only an answer that
/// lacks one of the records is resolved, explicitly on every road interface (never "any": the system answers "any" on a Hyper-V interface about nine times in ten), again and again with a
/// short backoff (0.25, 0.5, 1, 2, 5 s, then every 5 s) for as long as the PTR is seen. A resolve that does not answer within 3 s is given up and the next one is made; one never blocks another.
/// </para>
/// Goodbyes are reported by the system (PTR with TTL 0); besides, the browse is started again every <see cref="RefreshInterval"/> and what does not come back is dropped.
/// </summary>
public sealed class SuperDropDnsSdTransport : ISuperDropTransport
{
    public const string ServiceType = "_sxnearby._tcp.local";
    public static readonly TimeSpan RefreshInterval = TimeSpan.FromSeconds(60);
    private readonly TimeSpan _settle;
    internal static readonly TimeSpan[] DefaultBackoff = [.. new[] { 0.25, 0.5, 1, 2, 5 }.Select(TimeSpan.FromSeconds)];
    internal static readonly TimeSpan ResolveTimeout = TimeSpan.FromSeconds(3);
    private static readonly TimeSpan AliveFor = TimeSpan.FromSeconds(90);

    private readonly object _gate = new();
    private readonly ISuperDropDnsSdApi _api;
    private readonly string _hostName;
    private readonly TimeSpan _refresh;
    private readonly TimeSpan[] _backoff;
    private readonly Func<IReadOnlyList<SuperDropAdapter>> _readAdapters;
    private readonly TimeSpan _resolveTimeout;
    private bool _browsing, _disposed;
    private Timer? _timer;
    private readonly Dictionary<string, Known> _known = new(StringComparer.Ordinal);
    private readonly Dictionary<string, string> _hosts = new(StringComparer.Ordinal);
    private long _cycle;
    private SuperDropTransportStatus _status = new(false, false);
    private IReadOnlyList<SuperDropAdapter> _adapters = [];
    private long _adaptersAt;

    private sealed class PortInfo
    {
        public uint Ttl;
        public long At, FirstSeen;
        public long LastSeenCycle;
    }

    private sealed class EndInfo(SuperDropEndpoint endpoint, long cycle)
    {
        public SuperDropEndpoint Endpoint = endpoint;
        public long LastSeenCycle = cycle;
    }

    private sealed class Known
    {
        public long LastSeenCycle;
        public long LastSeenTicks;
        public SuperDropFoundService? Reported;
        public bool Looping;
        public string Fqdn = "";
        public byte[]? Txt;
        public uint TxtTtl;
        public long TxtAt;
        public readonly Dictionary<int, PortInfo> Ports = [];
        public readonly Dictionary<(string, int), EndInfo> Ends = [];
        public string? Host;     // what the last answer named as the SRV host (for the host query when no address came)
        public int HostPort;
    }

    /// <summary>The remaining life of a record seen with <paramref name="ttl"/> at <paramref name="at"/>: a cached copy ages, a fresh announcement starts at its full TTL.</summary>
    private static double Remaining(uint ttl, long at, long now) => ttl - (now - at) / 1000.0;

    /// <param name="hostName">This computer's own name (no domain); default <c>Dns.GetHostName()</c>.</param>
    public SuperDropDnsSdTransport(string? hostName = null, TimeSpan? refresh = null)
        : this(new SuperDropWindnsApi(), hostName, refresh, null, null, null) { }

    internal SuperDropDnsSdTransport(ISuperDropDnsSdApi api, string? hostName, TimeSpan? refresh, TimeSpan[]? backoff, Func<IReadOnlyList<SuperDropAdapter>>? adapters, TimeSpan? resolveTimeout, TimeSpan? settle = null)
    {
        _settle = settle ?? TimeSpan.FromSeconds(8);
        _api = api;
        _hostName = (hostName ?? Dns.GetHostName()).Trim();
        _refresh = refresh ?? RefreshInterval;
        _backoff = backoff ?? DefaultBackoff;
        _readAdapters = adapters ?? SuperDropAdapters.Read;
        _resolveTimeout = resolveTimeout ?? ResolveTimeout;
        _api.Browsed += OnBrowsed;
        _api.Registered += OnRegistered;
    }

    private (SuperDropId Id, byte[] Txt, int Port)? _announced;
    private int _registrationRetries;
    internal TimeSpan RegistrationRetryDelay { get; set; } = TimeSpan.FromSeconds(3);

    /// <summary>
    /// The system's answer to a registration. Measured: two processes registering the SAME instance name on one PC are both accepted (no rename, no conflict); the completion of a withdrawn
    /// registration answers 9701 (the record is gone) after the fact, which is no failure. Anything else while this computer means to be announced is a refusal (a name conflict on the network
    /// is one): it is said in words and the registration is tried again up to three times, 3 s apart (a hand-over's other side lets go within that). The name is never changed: it is the ID.
    /// </summary>
    private void OnRegistered(uint status)
    {
        Trace?.Invoke($"registered status={status}");
        (SuperDropId Id, byte[] Txt, int Port)? again;
        lock (_gate)
        {
            if (_disposed || _announced is null || status is 0 or 9506 or 9701) { if (status == 0 && _announced is not null) { _registrationRetries = 0; Set(st => st with { Announcing = true, Problem = st.Problem is { } p && p.StartsWith("The announcement") ? null : st.Problem }); } return; }
            again = _announced;
        }
        Problem($"The announcement was not accepted (code {status}).");
        if (_registrationRetries++ >= 3) return;
        _ = Task.Delay(RegistrationRetryDelay).ContinueWith(_ =>
        {
            lock (_gate) { if (_disposed || _announced is null || !ReferenceEquals(_announced.Value.Txt, again!.Value.Txt)) return; }
            Announce(again!.Value.Id, again.Value.Txt, again.Value.Port);
        }, TaskScheduler.Default);
    }

    public event Action<SuperDropFoundService>? Found;
    public event Action<string>? Gone;
    public event Action<SuperDropTransportStatus>? StatusChanged;

    public SuperDropTransportStatus Status { get { lock (_gate) return _status; } }

    /// <summary>The host name this PC announces: exactly its own, in <c>.local</c>.</summary>
    public string AnnouncedHost => _hostName + ".local";

    /// <summary>The SRV host the system reported for each service (evidence).</summary>
    public IReadOnlyDictionary<string, string> ResolvedHosts { get { lock (_gate) return new Dictionary<string, string>(_hosts); } }

    /// <summary>What the transport saw and did, one line each (for a measurement run; never TXT contents).</summary>
    public event Action<string>? Trace;

    private void Set(Func<SuperDropTransportStatus, SuperDropTransportStatus> change)
    {
        SuperDropTransportStatus now;
        lock (_gate) { _status = now = change(_status); }
        StatusChanged?.Invoke(now);
    }

    private void Problem(string sentence)
    {
        SuperDropTransportStatus now;
        lock (_gate) { _status = now = _status with { Problem = sentence, Announcing = false }; }
        StatusChanged?.Invoke(now);
    }

    private IReadOnlyList<SuperDropAdapter> Adapters()
    {
        lock (_gate)
        {
            if (_adapters.Count == 0 || Environment.TickCount64 - _adaptersAt > 2000) { _adapters = _readAdapters(); _adaptersAt = Environment.TickCount64; }
            return _adapters;
        }
    }

    // ------------------------------------------------------------------ announcing

    /// <summary>TXT bytes (RFC 6763 §6) to the key and value strings the system takes. A value that is not UTF-8 cannot be carried and refuses the announcement in words.</summary>
    internal static (string[] Keys, string[] Values)? SplitTxt(ReadOnlySpan<byte> txt)
    {
        var keys = new List<string>();
        var values = new List<string>();
        var at = 0;
        var strict = new UTF8Encoding(false, true);
        while (at < txt.Length)
        {
            var length = txt[at++];
            if (at + length > txt.Length) return null;
            var entry = txt.Slice(at, length);
            at += length;
            if (entry.Length == 0) continue;
            var split = entry.IndexOf((byte)'=');
            try
            {
                keys.Add(strict.GetString(split >= 0 ? entry[..split] : entry));
                values.Add(split >= 0 ? strict.GetString(entry[(split + 1)..]) : "");
            }
            catch (DecoderFallbackException) { return null; }
        }
        return ([.. keys], [.. values]);
    }

    /// <summary>The wire TXT back from what the system reports: <c>key=value</c> per entry, UTF-8.</summary>
    internal static byte[] JoinTxt(IReadOnlyList<string> keys, IReadOnlyList<string> values)
    {
        var bytes = new List<byte>();
        for (var i = 0; i < keys.Count; i++)
        {
            var entry = Encoding.UTF8.GetBytes(keys[i] + "=" + (i < values.Count ? values[i] : ""));
            if (entry.Length > 255) continue;
            bytes.Add((byte)entry.Length);
            bytes.AddRange(entry);
        }
        return [.. bytes];
    }

    /// <summary>TXT as the system's browse hands it: each string is already <c>key=value</c>.</summary>
    internal static byte[] JoinTxtStrings(IReadOnlyList<string> strings)
    {
        var bytes = new List<byte>();
        foreach (var text in strings)
        {
            var entry = Encoding.UTF8.GetBytes(text);
            if (entry.Length is 0 or > 255) continue;
            bytes.Add((byte)entry.Length);
            bytes.AddRange(entry);
        }
        return [.. bytes];
    }

    public Task AnnounceAsync(SuperDropId id, byte[] txt, int port, CancellationToken cancel = default) => Task.Run(() => Announce(id, txt, port), cancel);

    /// <summary>The registrations to make: one per road adapter with its own IPv4 address, or one on every interface when no road is known.</summary>
    internal static IReadOnlyList<DnsRegistration> PlanRegistrations(string instanceFqdn, string host, int port, string[] keys, string[] values, IReadOnlyList<SuperDropAdapter> adapters)
    {
        var plan = new List<DnsRegistration>();
        foreach (var adapter in adapters.Where(a => a.IsRoad))
        {
            var v4 = adapter.Ipv4.FirstOrDefault(a => !a.ToString().StartsWith("169.254.", StringComparison.Ordinal)) ?? adapter.Ipv4.FirstOrDefault();
            if (v4 is not null) plan.Add(new DnsRegistration(instanceFqdn, host, port, keys, values, adapter.Index, v4));
        }
        if (plan.Count == 0) plan.Add(new DnsRegistration(instanceFqdn, host, port, keys, values, 0, null));
        return plan;
    }

    private void Announce(SuperDropId id, byte[] txt, int port)
    {
        lock (_gate)
        {
            if (_disposed) return;
            _api.Deregister();
            _announced = (id, txt, port);
            var split = SplitTxt(txt);
            if (split is null) { Problem("This computer's announcement has bytes the system's DNS-SD cannot carry."); return; }
            var (keys, values) = split.Value;
            var fqdn = id.InstanceName + "." + ServiceType;
            var plan = PlanRegistrations(fqdn, AnnouncedHost, port, keys, values, Adapters());
            var status = _api.Register(plan);
            Trace?.Invoke($"register {plan.Count}x " + string.Join(" ", plan.Select(p => $"if={p.InterfaceIndex}/{p.V4}")) + $" status={status}");
            if (status != 0 && plan.Any(p => p.InterfaceIndex != 0))
            {
                // the system would not take a per-road registration: one on every interface still announces us
                status = _api.Register([new DnsRegistration(fqdn, AnnouncedHost, port, keys, values, 0, null)]);
                Trace?.Invoke($"register fallback every interface status={status}");
            }
            if (status != 0) { Problem($"The system's DNS-SD refused the announcement (code {status})."); return; }
        }
        Set(s => s with { Announcing = true, Problem = s.Problem is { } p && p.StartsWith("The system") ? null : s.Problem });
    }

    public Task WithdrawAsync(CancellationToken cancel = default)
    {
        lock (_gate) { _announced = null; _api.Deregister(); }
        Set(s => s with { Announcing = false });
        return Task.CompletedTask;
    }

    // ------------------------------------------------------------------ browsing

    public void StartBrowsing()
    {
        lock (_gate)
        {
            if (_disposed || _browsing) return;
            _browsing = true;
            BrowseLocked();
            _timer = new Timer(_ => Cycle(), null, _refresh, _refresh);
        }
        Set(s => s with { Browsing = true });
    }

    private void BrowseLocked()
    {
        _cycle++;
        var status = _api.Browse(ServiceType);
        if (status != 0) _ = Task.Run(() => Problem($"The system's DNS-SD could not look for other computers (code {status})."));
    }

    private void Cycle()
    {
        long cycle;
        lock (_gate)
        {
            if (_disposed || !_browsing) return;
            BrowseLocked();
            cycle = _cycle;
        }
        // after the new browse had time to hear every answer, what it did not hear again is gone (goodbyes are not trusted to arrive)
        _ = Task.Delay(_settle).ContinueWith(_ => Sweep(cycle), TaskScheduler.Default);
    }

    private void Sweep(long cycle)
    {
        var gone = new List<string>();
        var changed = new List<SuperDropFoundService>();
        lock (_gate)
        {
            if (_disposed || cycle != _cycle) return;
            foreach (var (name, known) in _known.ToList())
            {
                if (known.LastSeenCycle < cycle) { _known.Remove(name); _hosts.Remove(name); gone.Add(name); continue; }
                // a service that is still there but whose old port or address no browse of this cycle heard is stale (its goodbye may have been lost): it is dropped and the rest reported again
                var before = known.Ends.Count + known.Ports.Count;
                foreach (var key in known.Ends.Where(e => e.Value.LastSeenCycle < cycle).Select(e => e.Key).ToList()) known.Ends.Remove(key);
                foreach (var key in known.Ports.Where(e => e.Value.LastSeenCycle < cycle).Select(e => e.Key).ToList()) known.Ports.Remove(key);
                if (known.Ends.Count + known.Ports.Count != before && Compose(name, known) is { } service) changed.Add(service);
                else if (known.Ends.Count == 0) known.Reported = null;
            }
        }
        foreach (var name in gone) Gone?.Invoke(name);
        foreach (var service in changed) Found?.Invoke(service);
    }

    private static string Label(string fqdn)
    {
        var at = fqdn.IndexOf("." + ServiceType, StringComparison.OrdinalIgnoreCase);
        return at > 0 ? fqdn[..at] : fqdn;
    }

    private void OnBrowsed(IReadOnlyList<DnsRecord> records)
    {
        try
        {
            var srv = new Dictionary<string, List<DnsRecord>>(StringComparer.OrdinalIgnoreCase);
            var txt = new Dictionary<string, List<DnsRecord>>(StringComparer.OrdinalIgnoreCase);
            var addresses = new Dictionary<string, List<IPAddress>>(StringComparer.OrdinalIgnoreCase);
            foreach (var r in records)
            {
                switch (r.Type)
                {
                    case DnsRecord.Srv when r.Ttl > 0: Add(srv, r.Name, r); break;
                    case DnsRecord.Txt when r.Ttl > 0: Add(txt, r.Name, r); break;
                    case DnsRecord.A or DnsRecord.Aaaa when r.Address is not null && r.Ttl > 0:
                        if (!addresses.TryGetValue(r.Name, out var list)) addresses[r.Name] = list = [];
                        if (!list.Contains(r.Address)) list.Add(r.Address);
                        break;
                }
            }
            Trace?.Invoke($"browse ptr={records.Count(r => r.Type == DnsRecord.Ptr)} srv={srv.Values.Sum(l => l.Count)} txt={txt.Values.Sum(l => l.Count)} addr={addresses.Values.Sum(l => l.Count)}");
            foreach (var ptr in records.Where(r => r.Type == DnsRecord.Ptr && !string.IsNullOrEmpty(r.Target)))
            {
                var fqdn = ptr.Target!;
                var label = Label(fqdn);
                if (ptr.Ttl == 0)
                {
                    bool had;
                    lock (_gate) { had = _known.Remove(label); _hosts.Remove(label); }
                    Trace?.Invoke($"goodbye {label[..Math.Min(8, label.Length)]}");
                    if (had) Gone?.Invoke(label);
                    continue;
                }
                lock (_gate)
                {
                    if (_disposed) return;
                    if (!_known.TryGetValue(label, out var known)) _known[label] = known = new Known();
                    known.LastSeenCycle = _cycle;
                    known.LastSeenTicks = Environment.TickCount64;
                    known.Fqdn = fqdn;
                }
                // everything the answer carries is used first. A newer SRV or TXT replaces an older one; two different ones in one answer (a cached copy next to a fresh one) are ranked by their TTL.
                byte[]? bytes = null;
                uint txtTtl = 0;
                if (txt.TryGetValue(fqdn, out var texts))
                {
                    var best = texts.OrderByDescending(t => t.Ttl).First();
                    bytes = JoinTxtStrings(best.Strings ?? []);
                    txtTtl = best.Ttl;
                }
                var sources = new List<Source>();
                if (srv.TryGetValue(fqdn, out var srvs))
                    foreach (var s in srvs.Where(s => s.Target is not null))
                    {
                        var found = addresses.TryGetValue(s.Target!, out var list) ? list : [];
                        sources.Add(new Source(s.Port, s.Ttl, s.Target!, BuildEndpoints(found, s.Port, Adapters())));
                    }
                var bestSource = sources.OrderByDescending(x => x.Ttl).FirstOrDefault();
                lock (_gate) { if (_known.TryGetValue(label, out var k) && bestSource is not null) { k.Host = bestSource.Host; k.HostPort = bestSource.Port; } }
                var service = Absorb(label, bytes, txtTtl, sources);
                if (service is not null) Found?.Invoke(service);
                bool needsMore;
                lock (_gate) needsMore = _known.TryGetValue(label, out var k2) && (k2.Reported is null) && !k2.Looping;
                if (needsMore) StartResolveLoop(label);
            }
        }
        catch (Exception e) { Trace?.Invoke("browse error " + e.GetType().Name); } // never unwind into the system
    }

    private static void Add(Dictionary<string, List<DnsRecord>> map, string name, DnsRecord record)
    {
        if (!map.TryGetValue(name, out var list)) map[name] = list = [];
        list.Add(record);
    }

    /// <summary>What one answer says of one service: an SRV (port, host) with its TTL and the endpoints its host's addresses came to.</summary>
    private sealed record Source(int Port, uint Ttl, string Host, IReadOnlyList<SuperDropEndpoint> Endpoints);

    /// <summary>
    /// Takes an answer into what is held for the service. A TXT that differs from the held one replaces it only when it is fresher (its TTL is more than what the held copy has left: a cached
    /// copy only ages); an SRV port is ranked the same way, and a service that shows two ports offers the newest first and keeps the older as second until a whole browse cycle has not heard it.
    /// Returns the service to report when what is offered changed, else null.
    /// </summary>
    private SuperDropFoundService? Absorb(string label, byte[]? txt, uint txtTtl, IReadOnlyList<Source> sources)
    {
        lock (_gate)
        {
            if (!_known.TryGetValue(label, out var known)) return null;
            var now = Environment.TickCount64;
            if (txt is not null)
            {
                if (known.Txt is null) { known.Txt = txt; known.TxtTtl = txtTtl; known.TxtAt = now; }
                else if (known.Txt.SequenceEqual(txt)) { if (txtTtl >= Remaining(known.TxtTtl, known.TxtAt, now)) { known.TxtTtl = txtTtl; known.TxtAt = now; } }
                else if (txtTtl >= Remaining(known.TxtTtl, known.TxtAt, now) || Remaining(known.TxtTtl, known.TxtAt, now) <= 0) { known.Txt = txt; known.TxtTtl = txtTtl; known.TxtAt = now; }
                // else: an older cached copy of a record that changed: it does not win
            }
            // an answer that names other SRV ports than the ones held and is at least as fresh REPLACES them (the Mac recreated its listener); the old port and its addresses go
            if (sources.Count > 0)
            {
                var newest = sources.Max(x => (double)x.Ttl);
                var named = sources.Select(x => x.Port).ToHashSet();
                foreach (var heldPort in known.Ports.Where(p => !named.Contains(p.Key) && newest >= Remaining(p.Value.Ttl, p.Value.At, now)).Select(p => p.Key).ToList())
                {
                    known.Ports.Remove(heldPort);
                    foreach (var key in known.Ends.Where(e => e.Key.Item2 == heldPort).Select(e => e.Key).ToList()) known.Ends.Remove(key);
                }
            }
            foreach (var source in sources)
            {
                if (!known.Ports.TryGetValue(source.Port, out var port)) known.Ports[source.Port] = port = new PortInfo { Ttl = source.Ttl, At = now, FirstSeen = now };
                else if (source.Ttl >= Remaining(port.Ttl, port.At, now)) { port.Ttl = source.Ttl; port.At = now; }
                port.LastSeenCycle = _cycle;
                _hosts[label] = source.Host;
                foreach (var e in source.Endpoints)
                {
                    // a computer has one IPv4 (and one link-local IPv6) per interface: a new one on the same road replaces the old
                    if (e.InterfaceId is not null && (e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork || e.Address.IsIPv6LinkLocal))
                        foreach (var key in known.Ends.Where(x => x.Value.Endpoint.InterfaceId == e.InterfaceId && x.Value.Endpoint.Port == e.Port && x.Value.Endpoint.Address.AddressFamily == e.Address.AddressFamily
                                                                   && (!x.Value.Endpoint.Address.Equals(e.Address))).Select(x => x.Key).ToList())
                            known.Ends.Remove(key);
                    known.Ends[(e.Address.ToString(), e.Port)] = new EndInfo(e, _cycle);
                }
            }
            return Compose(label, known);
        }
    }

    /// <summary>The service as held now, or null when it is not complete or is what was reported last. Caller holds the gate.</summary>
    private SuperDropFoundService? Compose(string label, Known known)
    {
        if (known.Txt is null || known.Ends.Count == 0) return null;
        var now = Environment.TickCount64;
        int Rank(int port) => known.Ports.TryGetValue(port, out var p) ? 0 : 1;
        var ordered = known.Ends.Values.Select(e => e.Endpoint)
            .OrderBy(e => Rank(e.Port))
            .ThenByDescending(e => known.Ports.TryGetValue(e.Port, out var p) ? Remaining(p.Ttl, p.At, now) : -1)
            .ThenByDescending(e => known.Ports.TryGetValue(e.Port, out var p) ? p.FirstSeen : 0)
            .ThenBy(e => e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork ? 0 : 1)
            .ThenBy(e => e.Road)
            .ToList();
        var service = new SuperDropFoundService(label, known.Txt, ordered);
        if (known.Reported is { } before && before.Txt.SequenceEqual(service.Txt)
            && before.Endpoints.Select(e => (e.Address, e.Port, e.Road)).SequenceEqual(service.Endpoints.Select(e => (e.Address, e.Port, e.Road)))) return null;
        known.Reported = service;
        Trace?.Invoke($"report {label[..Math.Min(8, label.Length)]} {string.Join(",", service.Endpoints.Select(e => e.Address + ":" + e.Port + "/" + e.Road))}");
        return service;
    }

    // ------------------------------------------------------------------ what an answer comes to

    /// <summary>
    /// The endpoints for the addresses of a computer, judged by the networks of THIS PC: an IPv4 address on a virtual switch is no road and is dropped; one on Wi-Fi or a cable is that road; one on no network of
    /// ours (a routed computer) is a road of the kind "other". Loopback, any, multicast are dropped. An IPv6 link-local address is useful only with its scope id, which the answer does not carry,
    /// so it is offered once per road adapter (and dropped when it is an address of one of our own virtual adapters). IPv4 comes first.
    /// </summary>
    internal static IReadOnlyList<SuperDropEndpoint> BuildEndpoints(IEnumerable<IPAddress> addresses, int port, IReadOnlyList<SuperDropAdapter> adapters)
    {
        var result = new List<SuperDropEndpoint>();
        var roads = adapters.Where(a => a.IsRoad).ToList();
        foreach (var address in addresses.Distinct())
        {
            if (IPAddress.IsLoopback(address) || address.Equals(IPAddress.Any) || address.Equals(IPAddress.IPv6Any)) continue;
            if (address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork)
            {
                var first = address.GetAddressBytes()[0];
                if (first >= 224 || first == 0) continue;
                var owner = SuperDropAddressRoads.Owner(address, adapters);
                if (owner is null) result.Add(new SuperDropEndpoint(address, port, SuperDropRoadKind.Other));
                else if (owner.IsRoad) result.Add(new SuperDropEndpoint(address, port, owner.Kind, owner.Id));
            }
            else if (address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetworkV6)
            {
                if (address.IsIPv6Multicast) continue;
                if (address.IsIPv6LinkLocal)
                {
                    var own = adapters.FirstOrDefault(a => a.Prefixes.Any(p => p.Address.Equals(new IPAddress(address.GetAddressBytes()))));
                    if (own is not null)
                    {
                        if (own.IsRoad) result.Add(new SuperDropEndpoint(new IPAddress(address.GetAddressBytes(), own.Index), port, own.Kind, own.Id));
                    }
                    else foreach (var road in roads) result.Add(new SuperDropEndpoint(new IPAddress(address.GetAddressBytes(), road.Index), port, road.Kind, road.Id));
                }
                else result.Add(new SuperDropEndpoint(address, port, SuperDropRoadKind.Other));
            }
        }
        return [.. result.OrderBy(e => e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork ? 0 : 1).ThenBy(e => e.Road)];
    }

    // ------------------------------------------------------------------ resolving, when an answer lacked something

    private void StartResolveLoop(string label)
    {
        lock (_gate)
        {
            if (_disposed || !_known.TryGetValue(label, out var known) || known.Looping || known.Reported is not null) return;
            known.Looping = true;
        }
        _ = Task.Run(() => ResolveLoop(label));
    }

    private bool StillWanted(string label)
    {
        lock (_gate)
            return !_disposed && _known.TryGetValue(label, out var k) && k.Reported is null && Environment.TickCount64 - k.LastSeenTicks < AliveFor.TotalMilliseconds;
    }

    private async Task ResolveLoop(string label)
    {
        try
        {
            for (var attempt = 0; StillWanted(label); attempt++)
            {
                string fqdn;
                lock (_gate) fqdn = _known[label].Fqdn;
                var adapters = Adapters();
                var interfaces = adapters.Where(a => a.IsRoad).Select(a => a.Index).Distinct().ToList();
                if (interfaces.Count == 0) interfaces.Add(0);
                foreach (var index in interfaces)
                {
                    if (!StillWanted(label)) return;
                    var answer = await ResolveOnce(fqdn, index).ConfigureAwait(false);
                    Trace?.Invoke($"resolve asked if={index} answered if={answer?.InterfaceIndex.ToString() ?? "none"} status={answer?.Status.ToString() ?? "timeout"} v4={answer?.V4} v6={(answer?.V6 is null ? "" : "yes")}");
                    if (answer is not { Status: 0 }) continue;
                    var found = new List<IPAddress>();
                    if (answer.V4 is not null) found.Add(answer.V4);
                    if (answer.V6 is not null) found.Add(answer.V6);
                    var endpoints = BuildEndpoints(found, answer.Port, adapters);
                    if (endpoints.Count == 0) continue;
                    lock (_gate) { if (_known.TryGetValue(label, out var k)) _hosts[label] = answer.Host; }
                    var reported = Absorb(label, JoinTxt(answer.Keys, answer.Values), 60, [new Source(answer.Port, 60, answer.Host, endpoints)]);
                    if (reported is not null) Found?.Invoke(reported);
                    return;
                }
                // the SRV and TXT came but no address: ask for the host's own A and AAAA records on each road interface
                string? host; int hostPort;
                lock (_gate) { var k = _known[label]; host = k.Host; hostPort = k.HostPort; }
                if (host is not null)
                {
                    foreach (var index in interfaces)
                    {
                        if (!StillWanted(label)) return;
                        var addresses = await QueryHostOnce(host, index).ConfigureAwait(false);
                        Trace?.Invoke($"host query {host} if={index} found={addresses?.Count.ToString() ?? "timeout"}");
                        if (addresses is not { Count: > 0 }) continue;
                        var endpoints = BuildEndpoints(addresses, hostPort, adapters);
                        if (endpoints.Count == 0) continue;
                        var reported = Absorb(label, null, 0, [new Source(hostPort, 60, host, endpoints)]);
                        if (reported is not null) Found?.Invoke(reported);
                        return;
                    }
                }
                await Task.Delay(_backoff[Math.Min(attempt, _backoff.Length - 1)]).ConfigureAwait(false);
            }
        }
        finally
        {
            lock (_gate) { if (_known.TryGetValue(label, out var k)) k.Looping = false; }
        }
    }

    private async Task<DnsResolveAnswer?> ResolveOnce(string fqdn, int index)
    {
        var done = new TaskCompletionSource<DnsResolveAnswer>(TaskCreationOptions.RunContinuationsAsynchronously);
        try { _api.Resolve(fqdn, index, a => done.TrySetResult(a)); }
        catch (Exception) { return null; }
        var winner = await Task.WhenAny(done.Task, Task.Delay(_resolveTimeout)).ConfigureAwait(false);
        return winner == done.Task ? done.Task.Result : null; // a late answer finds nobody waiting and is dropped; the next resolve is independent
    }

    private async Task<IReadOnlyList<IPAddress>?> QueryHostOnce(string host, int index)
    {
        var done = new TaskCompletionSource<IReadOnlyList<IPAddress>>(TaskCreationOptions.RunContinuationsAsynchronously);
        try { _api.ResolveHost(host, index, a => done.TrySetResult(a)); }
        catch (Exception) { return null; }
        var winner = await Task.WhenAny(done.Task, Task.Delay(_resolveTimeout)).ConfigureAwait(false);
        return winner == done.Task ? done.Task.Result : null;
    }

    // ------------------------------------------------------------------ the end

    public ValueTask DisposeAsync()
    {
        lock (_gate)
        {
            if (_disposed) return ValueTask.CompletedTask;
            _disposed = true;
            _timer?.Dispose();
            _api.Dispose();
            _known.Clear();
        }
        return ValueTask.CompletedTask;
    }
}
