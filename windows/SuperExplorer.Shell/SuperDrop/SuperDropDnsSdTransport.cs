using System.Net;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text;
using SuperExplorer.Core.SuperDrop;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.NetworkManagement.Dns;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// DNS-SD through the system's own DNS client (<c>windns.h</c>: DnsServiceRegister / Browse / Resolve), the service type <c>_sxnearby._tcp</c> in <c>local.</c> (§1).
/// Announces the hello as TXT, browses for the others and reports each with its TXT bytes and its endpoints (IPv4 first, an IPv6 link-local address with its scope id, each with the road it runs on).
/// The SRV host of the announcement is exactly this PC's own <c>&lt;hostname&gt;.local</c>. Nothing here opens a listener or a UDP socket of its own: the system's resolver does the multicast.
/// Whether the system reports a goodbye is not assumed: besides a PTR record with a TTL of 0 the browse is started again every <see cref="RefreshInterval"/> and what does not come back is dropped.
/// Adapters that are virtual switches or tunnels are never roads and never addresses.
/// </summary>
public sealed unsafe class SuperDropDnsSdTransport : ISuperDropTransport, ISuperDropRefreshable
{
    public const string ServiceType = "_sxnearby._tcp.local";
    public static readonly TimeSpan RefreshInterval = TimeSpan.FromSeconds(60);
    private static readonly TimeSpan SettleAfterRefresh = TimeSpan.FromSeconds(8);

    private readonly object _gate = new();
    private readonly string _hostName;
    private readonly TimeSpan _refresh;
    private GCHandle _self;
    private DNS_SERVICE_CANCEL* _browseCancel;
    private bool _browsing, _disposed;
    private Timer? _timer;
    private DNS_SERVICE_REGISTER_REQUEST* _registered;
    private DNS_SERVICE_INSTANCE* _registeredInstance;
    private readonly Dictionary<string, Known> _known = new(StringComparer.Ordinal);
    private long _cycle;
    private long _cycleStartedTicks;
    private SuperDropTransportStatus _status = new(false, false);

    private sealed class Known
    {
        public long LastSeenCycle;
        public SuperDropFoundService? Reported;
        public int Resolves;
    }

    /// <param name="hostName">This computer's own name (no domain); default <c>Dns.GetHostName()</c>.</param>
    public SuperDropDnsSdTransport(string? hostName = null, TimeSpan? refresh = null)
    {
        _hostName = (hostName ?? Dns.GetHostName()).Trim();
        _refresh = refresh ?? RefreshInterval;
        _self = GCHandle.Alloc(this);
    }

    public event Action<SuperDropFoundService>? Found;
    public event Action<string>? Gone;
    public event Action<SuperDropTransportStatus>? StatusChanged;

    public SuperDropTransportStatus Status { get { lock (_gate) return _status; } }

    /// <summary>The host name this PC announces: exactly its own, in <c>.local</c> (the SRV target must resolve back to this PC's own addresses).</summary>
    public string AnnouncedHost => _hostName + ".local";

    /// <summary>The SRV host and instance a resolve of this service reported last (evidence for the real check).</summary>
    public IReadOnlyDictionary<string, string> ResolvedHosts { get { lock (_gate) return new Dictionary<string, string>(_hosts); } }
    private readonly Dictionary<string, string> _hosts = new(StringComparer.Ordinal);

    /// <summary>Raw events for the evidence run: "ptr name ttl", "resolve name if ip…", never TXT contents.</summary>
    public event Action<string>? Trace;

    private void Set(Func<SuperDropTransportStatus, SuperDropTransportStatus> change)
    {
        SuperDropTransportStatus now;
        lock (_gate) { _status = now = change(_status); }
        StatusChanged?.Invoke(now);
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

    public Task AnnounceAsync(SuperDropId id, byte[] txt, int port, CancellationToken cancel = default) =>
        Task.Run(() => Announce(id, txt, port), cancel);

    private void Announce(SuperDropId id, byte[] txt, int port)
    {
        lock (_gate)
        {
            if (_disposed) return;
            WithdrawLocked();
            var split = SplitTxt(txt);
            if (split is null) { Problem("This computer's announcement has bytes the system's DNS-SD cannot carry."); return; }
            var (keys, values) = split.Value;
            var instanceName = id.InstanceName + "." + ServiceType;
            DNS_SERVICE_INSTANCE* instance;
            fixed (char* pName = instanceName) fixed (char* pHost = AnnouncedHost)
            {
                var keyPointers = new PCWSTR[keys.Length];
                var valuePointers = new PCWSTR[keys.Length];
                var handles = new List<GCHandle>();
                try
                {
                    for (var i = 0; i < keys.Length; i++)
                    {
                        var k = GCHandle.Alloc(keys[i] + "\0", GCHandleType.Pinned);
                        var v = GCHandle.Alloc(values[i] + "\0", GCHandleType.Pinned);
                        handles.Add(k); handles.Add(v);
                        keyPointers[i] = new PCWSTR((char*)k.AddrOfPinnedObject() + 0);
                        valuePointers[i] = new PCWSTR((char*)v.AddrOfPinnedObject() + 0);
                    }
                    fixed (PCWSTR* kp = keyPointers) fixed (PCWSTR* vp = valuePointers)
                        instance = PInvoke.DnsServiceConstructInstance(new PCWSTR(pName), new PCWSTR(pHost), null, null, (ushort)port, 0, 0, (uint)keys.Length, kp, vp);
                }
                finally { foreach (var h in handles) h.Free(); }
            }
            if (instance is null) { Problem("The system's DNS-SD could not build this computer's announcement."); return; }
            var request = (DNS_SERVICE_REGISTER_REQUEST*)NativeMemory.AllocZeroed((nuint)sizeof(DNS_SERVICE_REGISTER_REQUEST));
            request->Version = 1; // DNS_QUERY_REQUEST_VERSION1
            request->InterfaceIndex = 0; // every interface (the roads are judged by readers; virtual adapters answer to nobody)
            request->pServiceInstance = instance;
            request->pRegisterCompletionCallback = &OnRegistered;
            request->pQueryContext = (void*)GCHandle.ToIntPtr(_self);
            var status = PInvoke.DnsServiceRegister(request, null);
            const uint Pending = 9506; // DNS_REQUEST_PENDING
            if (status != Pending && status != 0)
            {
                PInvoke.DnsServiceFreeInstance(instance);
                NativeMemory.Free(request);
                Problem($"The system's DNS-SD refused the announcement (code {status}).");
                return;
            }
            _registered = request;
            _registeredInstance = instance;
        }
        Set(s => s with { Announcing = true, Problem = s.Problem is { } p && p.StartsWith("The system") ? null : s.Problem });
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static void OnRegistered(uint status, void* context, DNS_SERVICE_INSTANCE* instance)
    {
        try
        {
            if (GCHandle.FromIntPtr((IntPtr)context).Target is not SuperDropDnsSdTransport me) return;
            me.Trace?.Invoke($"registered status={status}");
            if (status != 0 && status != 9506) me.Problem($"The announcement was not accepted (code {status}).");
        }
        catch (Exception) { } // never unwind into the system
    }

    private void Problem(string sentence)
    {
        SuperDropTransportStatus now;
        lock (_gate) { _status = now = _status with { Problem = sentence, Announcing = false }; }
        StatusChanged?.Invoke(now);
    }

    public Task WithdrawAsync(CancellationToken cancel = default)
    {
        lock (_gate) WithdrawLocked();
        Set(s => s with { Announcing = false });
        return Task.CompletedTask;
    }

    private void WithdrawLocked()
    {
        if (_registered is null) return;
        PInvoke.DnsServiceDeRegister(_registered, null); // the system sends the goodbye (TTL 0)
        PInvoke.DnsServiceFreeInstance(_registeredInstance);
        NativeMemory.Free(_registered);
        _registered = null;
        _registeredInstance = null;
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
        _cycleStartedTicks = Environment.TickCount64;
        if (_browseCancel is not null) { PInvoke.DnsServiceBrowseCancel(_browseCancel); NativeMemory.Free(_browseCancel); _browseCancel = null; }
        _browseCancel = (DNS_SERVICE_CANCEL*)NativeMemory.AllocZeroed((nuint)sizeof(DNS_SERVICE_CANCEL));
        var name = Marshal.StringToHGlobalUni(ServiceType);
        var request = (DNS_SERVICE_BROWSE_REQUEST*)NativeMemory.AllocZeroed((nuint)sizeof(DNS_SERVICE_BROWSE_REQUEST));
        request->Version = 2; // DNS_QUERY_REQUEST_VERSION2: the callback gets DNS_QUERY_RESULT
        request->InterfaceIndex = 0;
        request->QueryName = new PCWSTR((char*)name);
        request->Anonymous.pBrowseCallbackV2 = &OnBrowse;
        request->pQueryContext = (void*)GCHandle.ToIntPtr(_self);
        var status = PInvoke.DnsServiceBrowse(request, _browseCancel);
        // the system keeps reading the request until the browse is cancelled: it is kept for the life of the browse (a few bytes per cycle)
        _ = status;
        if (status != 0 && status != 9506)
        {
            NativeMemory.Free(_browseCancel);
            _browseCancel = null;
            _ = Task.Run(() => Problem($"The system's DNS-SD could not look for other computers (code {status})."));
        }
    }

    /// <summary>The network changed or the PC woke: browse again now (what does not come back is dropped by the usual sweep).</summary>
    public void RefreshDiscovery() => Cycle();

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
        _ = Task.Delay(SettleAfterRefresh).ContinueWith(_ => Sweep(cycle), TaskScheduler.Default);
    }

    private void Sweep(long cycle)
    {
        var gone = new List<string>();
        lock (_gate)
        {
            if (_disposed || cycle != _cycle) return;
            foreach (var (name, known) in _known.ToList())
                if (known.LastSeenCycle < cycle) { _known.Remove(name); _hosts.Remove(name); gone.Add(name); }
        }
        foreach (var name in gone) Gone?.Invoke(name);
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static void OnBrowse(void* context, DNS_QUERY_RESULT* result)
    {
        try
        {
            if (GCHandle.FromIntPtr((IntPtr)context).Target is not SuperDropDnsSdTransport me || result is null) return;
            var seen = new List<(string Name, uint Ttl)>();
            for (var record = (DNS_RECORDW*)result->pQueryRecords; record is not null; record = record->pNext)
            {
                if (record->wType != 12 /* PTR */) continue;
                var target = record->Data.PTR.pNameHost.ToString();
                if (!string.IsNullOrEmpty(target)) seen.Add((target, record->dwTtl));
            }
            me.Heard(seen);
        }
        catch (Exception) { } // never unwind into the system
    }

    private static string Label(string fqdn)
    {
        var suffix = "." + ServiceType;
        var at = fqdn.IndexOf(suffix, StringComparison.OrdinalIgnoreCase);
        return at > 0 ? fqdn[..at] : fqdn;
    }

    private void Heard(List<(string Name, uint Ttl)> seen)
    {
        foreach (var (fqdn, ttl) in seen)
        {
            var label = Label(fqdn);
            Trace?.Invoke($"ptr {label} ttl={ttl}");
            if (ttl == 0)
            {
                bool had;
                lock (_gate) { had = _known.Remove(label); _hosts.Remove(label); }
                if (had) Gone?.Invoke(label);
                continue;
            }
            bool resolve;
            lock (_gate)
            {
                if (_disposed) return;
                if (!_known.TryGetValue(label, out var known)) _known[label] = known = new Known();
                known.LastSeenCycle = _cycle;
                resolve = known.Reported is null || known.Resolves == 0;
                if (resolve) known.Resolves++;
            }
            if (resolve) Resolve(fqdn, label);
        }
    }

    private sealed class ResolveJob(SuperDropDnsSdTransport owner, string label, nint name, nint request, nint cancel)
    {
        public readonly SuperDropDnsSdTransport Owner = owner;
        public readonly string Label = label;
        public readonly nint Name = name, Request = request, Cancel = cancel;
    }

    private void Resolve(string fqdn, string label)
    {
        var name = Marshal.StringToHGlobalUni(fqdn);
        var request = (DNS_SERVICE_RESOLVE_REQUEST*)NativeMemory.AllocZeroed((nuint)sizeof(DNS_SERVICE_RESOLVE_REQUEST));
        var cancel = (DNS_SERVICE_CANCEL*)NativeMemory.AllocZeroed((nuint)sizeof(DNS_SERVICE_CANCEL));
        var job = new ResolveJob(this, label, name, (nint)request, (nint)cancel);
        var handle = GCHandle.Alloc(job);
        request->Version = 1;
        request->InterfaceIndex = 0;
        request->QueryName = new PWSTR((char*)name);
        request->pResolveCompletionCallback = &OnResolved;
        request->pQueryContext = (void*)GCHandle.ToIntPtr(handle);
        var status = PInvoke.DnsServiceResolve(request, cancel);
        if (status != 0 && status != 9506)
        {
            handle.Free();
            Marshal.FreeHGlobal(name);
            NativeMemory.Free(request);
            NativeMemory.Free(cancel);
            lock (_gate) { if (_known.TryGetValue(label, out var k)) k.Resolves = 0; }
        }
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static void OnResolved(uint status, void* context, DNS_SERVICE_INSTANCE* instance)
    {
        var handle = GCHandle.FromIntPtr((IntPtr)context);
        var job = (ResolveJob)handle.Target!;
        try
        {
            job.Owner.Resolved(job.Label, status, instance);
        }
        catch (Exception) { }
        finally
        {
            if (instance is not null) PInvoke.DnsServiceFreeInstance(instance);
            Marshal.FreeHGlobal(job.Name);
            NativeMemory.Free((void*)job.Request);
            NativeMemory.Free((void*)job.Cancel);
            handle.Free();
        }
    }

    private void Resolved(string label, uint status, DNS_SERVICE_INSTANCE* instance)
    {
        if (status != 0 || instance is null)
        {
            lock (_gate) { if (_known.TryGetValue(label, out var k)) k.Resolves = 0; } // asked again at the next sighting
            Trace?.Invoke($"resolve {label} failed {status}");
            return;
        }
        var keys = new List<string>();
        var values = new List<string>();
        for (uint i = 0; i < instance->dwPropertyCount; i++)
        {
            keys.Add(instance->keys[i].ToString() ?? "");
            values.Add(instance->values is null ? "" : instance->values[i].ToString() ?? "");
        }
        var host = instance->pszHostName.ToString() ?? "";
        var adapters = SuperDropAdapters.Read();
        var index = (int)instance->dwInterfaceIndex;
        var adapter = SuperDropAdapters.ByIndex(adapters, index);
        var endpoints = new List<SuperDropEndpoint>();
        var port = (int)instance->wPort;
        // IPv4 first (§1.4: whichever the system offers first; we offer the one that needs no scope)
        var road = adapter is null ? SuperDropRoadKind.Other : adapter.Kind;
        var allowed = adapter is null ? index == 0 : adapter.IsRoad; // an interface that is not a road (Hyper-V switch, VPN) is no road to a computer
        if (allowed)
        {
            if (instance->ip4Address is not null)
            {
                var bytes = new byte[4];
                Marshal.Copy((IntPtr)instance->ip4Address, bytes, 0, 4);
                endpoints.Add(new SuperDropEndpoint(new IPAddress(bytes), port, road, adapter?.Id));
            }
            if (instance->ip6Address is not null)
            {
                var bytes = new byte[16];
                Marshal.Copy((IntPtr)instance->ip6Address, bytes, 0, 16);
                var address = new IPAddress(bytes);
                if (address.IsIPv6LinkLocal && index != 0) address = new IPAddress(bytes, index); // fe80:: is only reachable with its scope id
                endpoints.Add(new SuperDropEndpoint(address, port, road, adapter?.Id));
            }
        }
        Trace?.Invoke($"resolve {label} if={index} host={host} v4={instance->ip4Address is not null} v6={instance->ip6Address is not null} port={port} keys={keys.Count} road={(allowed ? road.ToString() : "none")}");
        if (endpoints.Count == 0) { lock (_gate) { if (_known.TryGetValue(label, out var k)) k.Resolves = 0; } return; }
        var txt = JoinTxt(keys, values);
        SuperDropFoundService service;
        lock (_gate)
        {
            if (!_known.TryGetValue(label, out var known)) return;
            _hosts[label] = host;
            // the system answers once per interface: what each one found is added to what is known, never replaces it
            var merged = new List<SuperDropEndpoint>(known.Reported?.Endpoints ?? []);
            foreach (var e in endpoints)
                if (!merged.Any(m => m.Address.Equals(e.Address) && m.Port == e.Port)) merged.Add(e);
            merged = [.. merged.OrderBy(e => e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork ? 0 : 1).ThenBy(e => e.Road)];
            service = new SuperDropFoundService(label, txt, merged);
            if (known.Reported is { } before && before.Txt.SequenceEqual(txt) && before.Endpoints.Count == merged.Count) return;
            known.Reported = service;
        }
        Found?.Invoke(service);
    }

    // ------------------------------------------------------------------ the end

    public ValueTask DisposeAsync()
    {
        List<string> gone;
        lock (_gate)
        {
            if (_disposed) return ValueTask.CompletedTask;
            _disposed = true;
            _timer?.Dispose();
            if (_browseCancel is not null) { PInvoke.DnsServiceBrowseCancel(_browseCancel); _browseCancel = null; } // the few bytes of the request stay: the system may still read them
            WithdrawLocked();
            gone = [.. _known.Keys];
            _known.Clear();
        }
        // the handle stays allocated: a late callback must still find a valid target (it reads _disposed through the owner) — a few bytes per transport
        _ = gone;
        return ValueTask.CompletedTask;
    }
}
