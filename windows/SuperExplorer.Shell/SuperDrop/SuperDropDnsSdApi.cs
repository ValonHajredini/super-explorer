using System.Net;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.NetworkManagement.Dns;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>One record of a browse answer. The system hands over the PTR with the SRV, TXT, A and AAAA that came with it (no interface index: that is only in a resolve).</summary>
internal sealed record DnsRecord(ushort Type, string Name, uint Ttl)
{
    public const ushort A = 1, Ptr = 12, Txt = 16, Aaaa = 28, Srv = 33;
    public string? Target { get; init; }          // PTR: the instance; SRV: the host
    public int Port { get; init; }                // SRV
    public IReadOnlyList<string>? Strings { get; init; } // TXT: "key=value" each
    public IPAddress? Address { get; init; }      // A / AAAA
}

/// <summary>What one resolve answered: on which interface, with what status, and what it found.</summary>
internal sealed record DnsResolveAnswer(uint Status, int InterfaceIndex, string Host, int Port, IReadOnlyList<string> Keys, IReadOnlyList<string> Values, IPAddress? V4, IPAddress? V6);

/// <summary>One registration the system is asked to make: this instance, on this interface (0 = every one), with this address when given.</summary>
internal sealed record DnsRegistration(string InstanceFqdn, string Host, int Port, IReadOnlyList<string> Keys, IReadOnlyList<string> Values, int InterfaceIndex, IPAddress? V4);

/// <summary>
/// The four calls of the system's DNS-SD that the transport uses (<c>DnsServiceBrowse</c>, <c>DnsServiceResolve</c>, <c>DnsServiceRegister</c>, <c>DnsServiceDeRegister</c>) and nothing else,
/// so the retry logic can be tested against a fake that answers on the wrong interface or not at all.
/// </summary>
internal interface ISuperDropDnsSdApi : IDisposable
{
    /// <summary>One browse answer: every record the system handed over in one callback.</summary>
    event Action<IReadOnlyList<DnsRecord>>? Browsed;
    /// <summary>Starts (or restarts) the browse for the service type; a non-zero return is the system's error code.</summary>
    uint Browse(string serviceType);
    void CancelBrowse();
    /// <summary>Asks for one instance on one interface (0 = any). The callback is always called once: with a status of 0 and the data, or with the failure; never twice, never never (a timeout is the caller's).</summary>
    void Resolve(string instanceFqdn, int interfaceIndex, Action<DnsResolveAnswer> done);
    /// <summary>
    /// Asks the system's DNS client for the A and AAAA records of a <c>.local</c> host over multicast on one interface (0 = any). The callback is called once with every address found (maybe none).
    /// Used when an instance's SRV and TXT arrived but no address did.
    /// </summary>
    void ResolveHost(string host, int interfaceIndex, Action<IReadOnlyList<IPAddress>> done);
    /// <summary>The system's completion status of a registration (0 = it is announced; anything else, a name conflict for one, is a refusal).</summary>
    event Action<uint>? Registered;
    /// <summary>Registers (replacing what this API registered before); a non-zero return is the system's error code.</summary>
    uint Register(IReadOnlyList<DnsRegistration> registrations);
    void Deregister();
}

/// <summary>The real thing: <c>windns.h</c> through CsWin32. Callbacks never let an exception unwind into the system.</summary>
internal sealed unsafe class SuperDropWindnsApi : ISuperDropDnsSdApi
{
    private const uint Pending = 9506; // DNS_REQUEST_PENDING
    private readonly object _gate = new();
    private GCHandle _self;
    private DNS_SERVICE_CANCEL* _browseCancel;
    private readonly List<(nint Request, nint Instance)> _registered = [];
    private bool _disposed;

    public SuperDropWindnsApi() => _self = GCHandle.Alloc(this);

    public event Action<IReadOnlyList<DnsRecord>>? Browsed;

    public uint Browse(string serviceType)
    {
        lock (_gate)
        {
            if (_disposed) return 0;
            if (_browseCancel is not null) { PInvoke.DnsServiceBrowseCancel(_browseCancel); NativeMemory.Free(_browseCancel); _browseCancel = null; }
            _browseCancel = (DNS_SERVICE_CANCEL*)NativeMemory.AllocZeroed((nuint)sizeof(DNS_SERVICE_CANCEL));
            var name = Marshal.StringToHGlobalUni(serviceType);
            var request = (DNS_SERVICE_BROWSE_REQUEST*)NativeMemory.AllocZeroed((nuint)sizeof(DNS_SERVICE_BROWSE_REQUEST));
            request->Version = 2; // DNS_QUERY_REQUEST_VERSION2: the callback gets DNS_QUERY_RESULT
            request->InterfaceIndex = 0;
            request->QueryName = new PCWSTR((char*)name);
            request->Anonymous.pBrowseCallbackV2 = &OnBrowse;
            request->pQueryContext = (void*)GCHandle.ToIntPtr(_self);
            var status = (uint)PInvoke.DnsServiceBrowse(request, _browseCancel); // request and name stay: the system reads them until the browse is cancelled
            if (status != 0 && status != Pending) { NativeMemory.Free(_browseCancel); _browseCancel = null; return status; }
            return 0;
        }
    }

    public void CancelBrowse()
    {
        lock (_gate)
        {
            if (_browseCancel is null) return;
            PInvoke.DnsServiceBrowseCancel(_browseCancel);
            _browseCancel = null; // not freed: a late callback may still look at it
        }
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static void OnBrowse(void* context, DNS_QUERY_RESULT* result)
    {
        try
        {
            if (GCHandle.FromIntPtr((IntPtr)context).Target is not SuperDropWindnsApi me || result is null || me._disposed) return;
            var records = new List<DnsRecord>();
            for (var r = (DNS_RECORDW*)result->pQueryRecords; r is not null; r = r->pNext)
            {
                var name = r->pName.ToString() ?? "";
                var record = new DnsRecord(r->wType, name, r->dwTtl);
                switch (r->wType)
                {
                    case DnsRecord.Ptr: record = record with { Target = r->Data.PTR.pNameHost.ToString() }; break;
                    case DnsRecord.Srv: record = record with { Target = r->Data.SRV.pNameTarget.ToString(), Port = r->Data.SRV.wPort }; break;
                    case DnsRecord.A: record = record with { Address = new IPAddress(BitConverter.GetBytes(r->Data.A.IpAddress)) }; break;
                    case DnsRecord.Aaaa:
                        var bytes = new byte[16];
                        for (var i = 0; i < 16; i++) bytes[i] = r->Data.AAAA.Ip6Address.IP6Byte[i];
                        record = record with { Address = new IPAddress(bytes) };
                        break;
                    case DnsRecord.Txt:
                        var strings = new List<string>();
                        var count = r->Data.TXT.dwStringCount;
                        var array = (PWSTR*)Unsafe.AsPointer(ref r->Data.TXT.pStringArray);
                        for (uint i = 0; i < count && i < 64; i++) strings.Add(array[i].ToString() ?? "");
                        record = record with { Strings = strings };
                        break;
                }
                records.Add(record);
            }
            me.Browsed?.Invoke(records);
        }
        catch (Exception) { } // never unwind into the system
    }

    private sealed class ResolveJob(Action<DnsResolveAnswer> done, nint name, nint request, nint cancel, int asked)
    {
        public readonly Action<DnsResolveAnswer> Done = done;
        public readonly nint Name = name, Request = request, Cancel = cancel;
        public readonly int Asked = asked;
    }

    public void Resolve(string instanceFqdn, int interfaceIndex, Action<DnsResolveAnswer> done)
    {
        var name = Marshal.StringToHGlobalUni(instanceFqdn);
        var request = (DNS_SERVICE_RESOLVE_REQUEST*)NativeMemory.AllocZeroed((nuint)sizeof(DNS_SERVICE_RESOLVE_REQUEST));
        var cancel = (DNS_SERVICE_CANCEL*)NativeMemory.AllocZeroed((nuint)sizeof(DNS_SERVICE_CANCEL));
        var handle = GCHandle.Alloc(new ResolveJob(done, name, (nint)request, (nint)cancel, interfaceIndex));
        request->Version = 1;
        request->InterfaceIndex = (uint)interfaceIndex;
        request->QueryName = new PWSTR((char*)name);
        request->pResolveCompletionCallback = &OnResolved;
        request->pQueryContext = (void*)GCHandle.ToIntPtr(handle);
        var status = (uint)PInvoke.DnsServiceResolve(request, cancel);
        if (status != 0 && status != Pending)
        {
            handle.Free();
            Marshal.FreeHGlobal(name);
            NativeMemory.Free(request);
            NativeMemory.Free(cancel);
            done(new DnsResolveAnswer(status, interfaceIndex, "", 0, [], [], null, null));
        }
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static void OnResolved(uint status, void* context, DNS_SERVICE_INSTANCE* instance)
    {
        // a late callback (after the transport was closed) must be harmless: nothing here may throw, and what was allocated for the request is always given back
        ResolveJob? job = null;
        GCHandle handle = default;
        try
        {
            handle = GCHandle.FromIntPtr((IntPtr)context);
            job = handle.Target as ResolveJob;
            if (job is null) return;
            DnsResolveAnswer answer;
            try
            {
                if (status != 0 || instance is null) answer = new DnsResolveAnswer(status == 0 ? 1u : status, job.Asked, "", 0, [], [], null, null);
                else
                {
                    var keys = new List<string>();
                    var values = new List<string>();
                    for (uint i = 0; i < instance->dwPropertyCount; i++)
                    {
                        keys.Add(instance->keys[i].ToString() ?? "");
                        values.Add(instance->values is null ? "" : instance->values[i].ToString() ?? "");
                    }
                    IPAddress? v4 = null, v6 = null;
                    if (instance->ip4Address is not null) { var b = new byte[4]; Marshal.Copy((IntPtr)instance->ip4Address, b, 0, 4); v4 = new IPAddress(b); }
                    if (instance->ip6Address is not null) { var b = new byte[16]; Marshal.Copy((IntPtr)instance->ip6Address, b, 0, 16); v6 = new IPAddress(b); }
                    answer = new DnsResolveAnswer(0, (int)instance->dwInterfaceIndex, instance->pszHostName.ToString() ?? "", instance->wPort, keys, values, v4, v6);
                }
            }
            catch (Exception) { answer = new DnsResolveAnswer(1, job.Asked, "", 0, [], [], null, null); }
            try { job.Done(answer); } catch (Exception) { }
        }
        catch (Exception) { }
        finally
        {
            try
            {
                if (instance is not null) PInvoke.DnsServiceFreeInstance(instance);
                if (job is not null)
                {
                    Marshal.FreeHGlobal(job.Name);
                    NativeMemory.Free((void*)job.Request);
                    NativeMemory.Free((void*)job.Cancel);
                }
                if (handle.IsAllocated) handle.Free();
            }
            catch (Exception) { }
        }
    }

    public void ResolveHost(string host, int interfaceIndex, Action<IReadOnlyList<IPAddress>> done) =>
        _ = Task.Run(() =>
        {
            var found = new List<IPAddress>();
            try
            {
                foreach (var type in new ushort[] { DnsRecord.A, DnsRecord.Aaaa })
                {
                    var name = Marshal.StringToHGlobalUni(host);
                    try
                    {
                        var request = new DNS_QUERY_REQUEST { Version = 1, QueryName = new PCWSTR((char*)name), QueryType = type, QueryOptions = 0x400 /* DNS_QUERY_MULTICAST_ONLY */, InterfaceIndex = (uint)interfaceIndex };
                        var result = new DNS_QUERY_RESULT { Version = 1 };
                        var status = PInvoke.DnsQueryEx(&request, &result, null); // no callback: answers when done
                        if (status == 0 && result.pQueryRecords is not null)
                        {
                            for (var r = (DNS_RECORDW*)result.pQueryRecords; r is not null; r = r->pNext)
                            {
                                if (r->wType == DnsRecord.A) found.Add(new IPAddress(BitConverter.GetBytes(r->Data.A.IpAddress)));
                                else if (r->wType == DnsRecord.Aaaa)
                                {
                                    var b = new byte[16];
                                    for (var i = 0; i < 16; i++) b[i] = r->Data.AAAA.Ip6Address.IP6Byte[i];
                                    found.Add(new IPAddress(b));
                                }
                            }
                            PInvoke.DnsFree(result.pQueryRecords, DNS_FREE_TYPE.DnsFreeRecordList);
                        }
                    }
                    finally { Marshal.FreeHGlobal(name); }
                }
            }
            catch (Exception) { }
            try { done(found); } catch (Exception) { }
        });

    public uint Register(IReadOnlyList<DnsRegistration> registrations)
    {
        lock (_gate)
        {
            if (_disposed) return 0;
            DeregisterLocked();
            foreach (var registration in registrations)
            {
                var instance = Construct(registration);
                if (instance is null) { DeregisterLocked(); return 1; }
                var request = (DNS_SERVICE_REGISTER_REQUEST*)NativeMemory.AllocZeroed((nuint)sizeof(DNS_SERVICE_REGISTER_REQUEST));
                request->Version = 1; // DNS_QUERY_REQUEST_VERSION1
                request->InterfaceIndex = (uint)registration.InterfaceIndex;
                request->pServiceInstance = instance;
                request->pRegisterCompletionCallback = &OnRegistered;
                request->pQueryContext = (void*)GCHandle.ToIntPtr(_self);
                var status = PInvoke.DnsServiceRegister(request, null);
                if (status != 0 && status != Pending)
                {
                    PInvoke.DnsServiceFreeInstance(instance);
                    NativeMemory.Free(request);
                    DeregisterLocked();
                    return status;
                }
                _registered.Add(((nint)request, (nint)instance));
            }
            return 0;
        }
    }

    private static DNS_SERVICE_INSTANCE* Construct(DnsRegistration r)
    {
        var handles = new List<GCHandle>();
        try
        {
            var keyPointers = new PCWSTR[r.Keys.Count];
            var valuePointers = new PCWSTR[r.Keys.Count];
            for (var i = 0; i < r.Keys.Count; i++)
            {
                var k = GCHandle.Alloc(r.Keys[i] + "\0", GCHandleType.Pinned);
                var v = GCHandle.Alloc(r.Values[i] + "\0", GCHandleType.Pinned);
                handles.Add(k); handles.Add(v);
                keyPointers[i] = new PCWSTR((char*)k.AddrOfPinnedObject());
                valuePointers[i] = new PCWSTR((char*)v.AddrOfPinnedObject());
            }
            uint ip4 = 0;
            if (r.V4 is not null) ip4 = BitConverter.ToUInt32(r.V4.GetAddressBytes(), 0);
            fixed (char* pName = r.InstanceFqdn) fixed (char* pHost = r.Host)
            fixed (PCWSTR* kp = keyPointers) fixed (PCWSTR* vp = valuePointers)
                return PInvoke.DnsServiceConstructInstance(new PCWSTR(pName), new PCWSTR(pHost), r.V4 is null ? null : &ip4, null, (ushort)r.Port, 0, 0, (uint)r.Keys.Count, kp, vp);
        }
        finally { foreach (var h in handles) h.Free(); }
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static void OnRegistered(uint status, void* context, DNS_SERVICE_INSTANCE* instance)
    {
        try { if (GCHandle.FromIntPtr((IntPtr)context).Target is SuperDropWindnsApi me) me.Registered?.Invoke(status); } catch (Exception) { }
    }

    /// <summary>The system's completion status of a registration (0 = it is announced).</summary>
    public event Action<uint>? Registered;

    public void Deregister() { lock (_gate) DeregisterLocked(); }

    private void DeregisterLocked()
    {
        foreach (var (request, instance) in _registered)
        {
            PInvoke.DnsServiceDeRegister((DNS_SERVICE_REGISTER_REQUEST*)request, null); // the system sends the goodbye (TTL 0)
            PInvoke.DnsServiceFreeInstance((DNS_SERVICE_INSTANCE*)instance);
            NativeMemory.Free((void*)request);
        }
        _registered.Clear();
    }

    public void Dispose()
    {
        lock (_gate)
        {
            if (_disposed) return;
            _disposed = true;
            if (_browseCancel is not null) { PInvoke.DnsServiceBrowseCancel(_browseCancel); _browseCancel = null; }
            DeregisterLocked();
        }
    }
}
