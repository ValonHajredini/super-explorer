using System.Net;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using SuperExplorer.Core.SuperDrop;
using Windows.Win32;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>A connected network as the Network List Manager names it (what Windows calls "Public" or "Private").</summary>
public enum SuperDropNetworkCategory { Public, Private, Domain, Unknown }

public sealed record SuperDropNetworkInfo(string Name, SuperDropNetworkCategory Category, IReadOnlyList<string> AdapterIds);

/// <summary>What Windows Firewall says about this program on the current profile. Every field is null when it could not be read ("can't tell").</summary>
public sealed record SuperDropFirewallFacts(
    IReadOnlyList<string> Profiles, bool? Enabled, bool? BlocksAllInbound, bool? BlockRuleForProgram, bool? AllowRuleForProgram, string? BlockRuleName);

/// <summary>
/// Read-only questions about this PC's network, for the map, the visibility rule (§16.5) and the "why can't I see the other computer?" list (§19.2): networks and their category
/// (Network List Manager), the links (router and its hardware address), a VPN, and the firewall. Nothing here changes anything, asks for administrator rights or opens a socket for listening.
/// Blocking and sometimes slow (COM, ARP): call from a worker thread. Any failure is "can't tell" (null / empty), never an exception.
/// </summary>
[System.Runtime.InteropServices.ComImport, System.Runtime.InteropServices.Guid("DCB00005-570F-4A9B-8D69-199FDBA5723B"), System.Runtime.InteropServices.InterfaceType(System.Runtime.InteropServices.ComInterfaceType.InterfaceIsDual)]
internal interface INetworkConnectionNative
{
    [return: System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.IUnknown)] object GetNetwork();
    [System.Runtime.InteropServices.PreserveSig] int get_IsConnectedToInternet(out int value);
    [System.Runtime.InteropServices.PreserveSig] int get_IsConnected(out int value);
    [System.Runtime.InteropServices.PreserveSig] int GetConnectivity(out int value);
    Guid GetConnectionId();
    Guid GetAdapterId();
}

public static class SuperDropProbes
{
    private static readonly Guid NetworkListManager = new("DCB00C01-570F-4A9B-8D69-199FDBA5723B");
    private static readonly Guid FirewallPolicy = new("E2B3C97F-6AE1-41AC-817A-F6F92166D7DD");

    // ------------------------------------------------------------------ networks

    /// <summary>The connected networks with their category. COM through late binding; an empty list when the service is not there.</summary>
    public static IReadOnlyList<SuperDropNetworkInfo> ReadNetworks()
    {
        try
        {
            var type = Type.GetTypeFromCLSID(NetworkListManager);
            if (type is null) return [];
            dynamic manager = Activator.CreateInstance(type)!;
            var list = new List<SuperDropNetworkInfo>();
            try
            {
                foreach (dynamic network in manager.GetNetworks(1)) // NLM_ENUM_NETWORK_CONNECTED
                {
                    try
                    {
                        string name = network.GetName();
                        int category = network.GetCategory();
                        var adapters = new List<string>();
                        foreach (dynamic connection in network.GetNetworkConnections())
                        {
                            try
                            {
                                var guid = ((INetworkConnectionNative)(object)connection).GetAdapterId(); // not automation-compatible: only the vtable can return a GUID
                                adapters.Add("{" + guid.ToString().ToUpperInvariant() + "}");
                            }
                            catch (Exception e) when (e is COMException or ArgumentException or FormatException or InvalidCastException or Microsoft.CSharp.RuntimeBinder.RuntimeBinderException or System.Reflection.TargetInvocationException) { }
                            finally { Release(connection); }
                        }
                        list.Add(new SuperDropNetworkInfo(name, category switch { 0 => SuperDropNetworkCategory.Public, 1 => SuperDropNetworkCategory.Private, 2 => SuperDropNetworkCategory.Domain, _ => SuperDropNetworkCategory.Unknown }, adapters));
                    }
                    finally { Release(network); }
                }
            }
            finally { Release(manager); }
            return list;
        }
        catch (Exception e) when (e is COMException or InvalidCastException or Microsoft.CSharp.RuntimeBinder.RuntimeBinderException or InvalidOperationException or PlatformNotSupportedException) { return []; }
    }

    /// <summary>Late-bound call or property get (the dynamic binder cannot pass an argument to an indexed property).</summary>
    private static object? Invoke(object com, string name, params object[] args) =>
        com.GetType().InvokeMember(name, System.Reflection.BindingFlags.InvokeMethod | System.Reflection.BindingFlags.GetProperty, null, com, args);

    private static void Release(object? com)
    {
        try { if (com is not null && Marshal.IsComObject(com)) Marshal.ReleaseComObject(com); } catch (Exception e) when (e is ArgumentException or InvalidComObjectException) { }
    }

    /// <summary>
    /// One link per road (§16.5, §19.4): the router's address and hardware address, wired or not, this PC's addresses, and the network's category from the Network List Manager.
    /// Virtual switches and tunnels are no network. A router address with no hardware address yet (right after waking) is <c>Pending</c>.
    /// </summary>
    public static IReadOnlyList<SuperDropWindowsLink> ReadLinks(IReadOnlyList<SuperDropAdapter>? adapters = null, IReadOnlyList<SuperDropNetworkInfo>? networks = null)
    {
        adapters ??= SuperDropAdapters.Read();
        networks ??= ReadNetworks();
        var links = new List<SuperDropWindowsLink>();
        foreach (var adapter in adapters.Where(a => a.IsRoad))
        {
            var gateway = adapter.Gateways.FirstOrDefault(g => g.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork);
            string? mac = null;
            if (gateway is not null) mac = ArpOf(gateway, adapter.Ipv4.FirstOrDefault());
            var inputs = new SuperDropNetworkInputs(gateway?.ToString(), mac, adapter.Kind == SuperDropRoadKind.Cable, adapter.Ipv4.Select(a => a.ToString()).ToList());
            var link = SuperDropNetworkFingerprint.Link(inputs);
            var network = networks.FirstOrDefault(n => n.AdapterIds.Contains(adapter.Id, StringComparer.OrdinalIgnoreCase));
            bool? isPublic = network is null ? null : network.Category == SuperDropNetworkCategory.Public ? true : false;
            links.Add(new SuperDropWindowsLink(link, isPublic));
        }
        return links;
    }

    /// <summary>The hardware address of an address on the local network, asked with one ARP request (what any program that connects does). Null when nothing answers.</summary>
    public static unsafe string? ArpOf(IPAddress address, IPAddress? source = null)
    {
        try
        {
            var mac = new byte[8];
            uint length = 8;
            var destination = BitConverter.ToUInt32(address.GetAddressBytes(), 0);
            var from = source is null ? 0u : BitConverter.ToUInt32(source.GetAddressBytes(), 0);
            fixed (byte* p = mac)
                if (PInvoke.SendARP(destination, from, p, &length) != 0 || length < 6) return null;
            return string.Join(':', mac.Take(6).Select(b => b.ToString("x2")));
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { return null; }
    }

    // ------------------------------------------------------------------ VPN

    /// <summary>Does the default route of this PC go through a VPN or tunnel (§19.2)? True / false, or null when it cannot be told.</summary>
    public static bool? VpnActive(IReadOnlyList<SuperDropAdapter>? adapters = null)
    {
        try
        {
            adapters ??= SuperDropAdapters.Read();
            if (adapters.Count == 0) return null;
            var words = new[] { "vpn", "wintun", "wireguard", "openvpn", "tap-windows", "anyconnect", "globalprotect", "fortinet", "nordlynx", "tailscale", "zerotier" };
            foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (nic.OperationalStatus != OperationalStatus.Up) continue;
                var text = (nic.Name + " " + nic.Description).ToLowerInvariant();
                var tunnel = nic.NetworkInterfaceType is NetworkInterfaceType.Tunnel or NetworkInterfaceType.Ppp || words.Any(text.Contains);
                if (!tunnel) continue;
                var properties = nic.GetIPProperties();
                // a tunnel that carries the default route has a gateway (or a 0.0.0.0/0 route over it, which Windows reports as a gateway on the adapter)
                if (properties.GatewayAddresses.Any(g => !IPAddress.Any.Equals(g.Address) && !IPAddress.IPv6Any.Equals(g.Address))) return true;
            }
            return false;
        }
        catch (Exception e) when (e is NetworkInformationException or InvalidOperationException) { return null; }
    }

    // ------------------------------------------------------------------ firewall

    public enum FirewallRuleVerdict { NotAboutThisProgram, Blocks, Allows }

    /// <summary>
    /// Does one firewall rule block or allow inbound connections to this very executable on the current profile(s)? Direction 1 = inbound, action 0 = block, profiles is the rule's bit mask
    /// (1 domain, 2 private, 4 public, 0x7FFFFFFF all). A rule that is off, outbound, for another profile or about another program says nothing.
    /// </summary>
    public static FirewallRuleVerdict RuleVerdict(string? application, bool enabled, int direction, int profiles, int action, string? executable, int currentProfiles)
    {
        if (string.IsNullOrEmpty(application) || string.IsNullOrEmpty(executable)) return FirewallRuleVerdict.NotAboutThisProgram;
        if (!string.Equals(Environment.ExpandEnvironmentVariables(application), executable, StringComparison.OrdinalIgnoreCase)) return FirewallRuleVerdict.NotAboutThisProgram;
        if (!enabled || direction != 1 || (profiles & currentProfiles) == 0) return FirewallRuleVerdict.NotAboutThisProgram;
        return action == 0 ? FirewallRuleVerdict.Blocks : FirewallRuleVerdict.Allows;
    }

    /// <summary>
    /// What Windows Firewall does to this program on the current profile(s): whether it is on, whether it blocks every inbound connection, and whether a rule blocks (or allows) this very executable.
    /// A BLOCK rule wins over an allow rule in Windows Firewall, so the checklist says "blocked" when one is found. Reading needs no administrator rights.
    /// </summary>
    public static SuperDropFirewallFacts ReadFirewall(string? executablePath = null)
    {
        executablePath ??= Environment.ProcessPath;
        try
        {
            var type = Type.GetTypeFromCLSID(FirewallPolicy);
            if (type is null) return new SuperDropFirewallFacts([], null, null, null, null, null);
            dynamic policy = Activator.CreateInstance(type)!;
            try
            {
                int current = policy.CurrentProfileTypes; // bit mask: 1 domain, 2 private, 4 public
                var profiles = new List<string>();
                if ((current & 1) != 0) profiles.Add("domain");
                if ((current & 2) != 0) profiles.Add("private");
                if ((current & 4) != 0) profiles.Add("public");
                bool? enabled = null, blockAll = null;
                foreach (var bit in new[] { 1, 2, 4 })
                {
                    if ((current & bit) == 0) continue;
                    try
                    {
                        enabled = (enabled ?? false) || (bool)Invoke((object)policy, "FirewallEnabled", bit)!;
                        blockAll = (blockAll ?? false) || (bool)Invoke((object)policy, "BlockAllInboundTraffic", bit)!;
                    }
                    catch (Exception e) when (e is COMException or Microsoft.CSharp.RuntimeBinder.RuntimeBinderException or System.Reflection.TargetInvocationException or InvalidCastException) { enabled = null; blockAll = null; }
                }
                bool? blockRule = null, allowRule = null;
                string? blockName = null;
                if (!string.IsNullOrEmpty(executablePath))
                {
                    blockRule = false;
                    allowRule = false;
                    foreach (dynamic rule in policy.Rules)
                    {
                        try
                        {
                            string? app = rule.ApplicationName;
                            var verdict = RuleVerdict(app, (bool)rule.Enabled, (int)rule.Direction, (int)rule.Profiles, (int)rule.Action, executablePath, current);
                            if (verdict == FirewallRuleVerdict.Blocks) { blockRule = true; blockName ??= rule.Name; }
                            else if (verdict == FirewallRuleVerdict.Allows) allowRule = true;
                        }
                        catch (Exception e) when (e is COMException or Microsoft.CSharp.RuntimeBinder.RuntimeBinderException) { }
                        finally { Release(rule); }
                    }
                }
                return new SuperDropFirewallFacts(profiles, enabled, blockAll, blockRule, allowRule, blockName);
            }
            finally { Release(policy); }
        }
        catch (Exception e) when (e is COMException or InvalidCastException or Microsoft.CSharp.RuntimeBinder.RuntimeBinderException or InvalidOperationException or PlatformNotSupportedException)
        {
            return new SuperDropFirewallFacts([], null, null, null, null, null);
        }
    }
}

/// <summary>Tells when the network changed (an address, a cable, Wi-Fi), once per burst. Managed notifications: no polling, nothing to administer.</summary>
public sealed class SuperDropNetworkWatcher : IDisposable
{
    private readonly Action _changed;
    private readonly Timer _debounce;
    private readonly TimeSpan _quiet;
    private bool _disposed;

    public SuperDropNetworkWatcher(Action changed, TimeSpan? quiet = null)
    {
        _changed = changed;
        _quiet = quiet ?? TimeSpan.FromSeconds(1);
        _debounce = new Timer(_ => { if (!_disposed) _changed(); }, null, Timeout.Infinite, Timeout.Infinite);
        NetworkChange.NetworkAddressChanged += OnChange;
        NetworkChange.NetworkAvailabilityChanged += OnAvailability;
    }

    private void OnChange(object? sender, EventArgs e) => Arm();
    private void OnAvailability(object? sender, NetworkAvailabilityEventArgs e) => Arm();

    /// <summary>A change is taken as one after the network has been quiet for the debounce time.</summary>
    internal void Arm() { if (!_disposed) _debounce.Change(_quiet, Timeout.InfiniteTimeSpan); }

    public void Dispose()
    {
        _disposed = true;
        NetworkChange.NetworkAddressChanged -= OnChange;
        NetworkChange.NetworkAvailabilityChanged -= OnAvailability;
        _debounce.Dispose();
    }
}
