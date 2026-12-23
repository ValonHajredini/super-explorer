using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text.Json;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>The people-lane stores keep their JSON here: <c>&lt;user data&gt;\settings\&lt;name&gt;.json</c>, written in one step.</summary>
public sealed class SuperDropSettingsFiles(string userData) : ISuperDropJsonFiles
{
    public string? Read(string name) => SettingsFile.Read(SettingsFile.PathFor(userData, name));
    public void Write(string name, string json) => SettingsFile.Write(SettingsFile.PathFor(userData, name), json);
}

/// <summary>
/// What the app listens with. The sessions and send lanes fill this in (the TLS listener of <c>Shell/SuperDrop</c>); the service only asks for the
/// port to announce and starts / stops it. <see cref="WillAskFirewall"/>: starting it for the first time makes Windows ask (§ the brief, item 5).
/// </summary>
public interface ISuperDropListenerHost
{
    /// <summary>The port the announcement carries; 0 while not listening.</summary>
    int Port { get; }
    bool WillAskFirewall { get; }
    Task StartAsync();
    Task StopAsync();
}

/// <summary>
/// The listener until the sessions lane brings the real one: it takes a connection and closes it. Under e2e it binds loopback only (Windows'
/// firewall never asks), otherwise every address on the default port, else any port (§19.3).
/// </summary>
public sealed class SuperDropPlaceholderListener(bool loopbackOnly) : ISuperDropListenerHost
{
    private TcpListener? listener;
    private CancellationTokenSource? stop;

    public int Port => listener is null ? 0 : ((IPEndPoint)listener.LocalEndpoint).Port;
    public bool WillAskFirewall => !loopbackOnly;

    public Task StartAsync()
    {
        if (listener is not null) return Task.CompletedTask;
        var address = loopbackOnly ? IPAddress.Loopback : IPAddress.Any;
        TcpListener? made = null;
        if (!loopbackOnly)
        {
            try { made = new TcpListener(address, SuperDropTypedAddress.DefaultPort); made.Start(); }
            catch (SocketException) { made = null; }
        }
        if (made is null) { made = new TcpListener(address, 0); made.Start(); }
        listener = made;
        stop = new CancellationTokenSource();
        _ = Task.Run(() => AcceptAsync(made, stop.Token));
        return Task.CompletedTask;
    }

    private static async Task AcceptAsync(TcpListener from, CancellationToken cancel)
    {
        while (!cancel.IsCancellationRequested)
        {
            try
            {
                using var client = await from.AcceptTcpClientAsync(cancel);
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException or SocketException or InvalidOperationException) { return; }
        }
    }

    public Task StopAsync()
    {
        stop?.Cancel();
        listener?.Stop();
        listener = null;
        return Task.CompletedTask;
    }
}

/// <summary>Finds nobody and announces nothing: an e2e app with no network folder, and a build that has no real transport yet.</summary>
public sealed class SuperDropQuietTransport(string? problem = null) : ISuperDropTransport
{
    public event Action<SuperDropFoundService>? Found { add { } remove { } }
    public event Action<string>? Gone { add { } remove { } }
    public event Action<SuperDropTransportStatus>? StatusChanged { add { } remove { } }
    public SuperDropTransportStatus Status => new(false, false, problem);
    public void StartBrowsing() { }
    public Task AnnounceAsync(SuperDropId id, byte[] txt, int port, CancellationToken cancel = default) => Task.CompletedTask;
    public Task WithdrawAsync(CancellationToken cancel = default) => Task.CompletedTask;
    public ValueTask DisposeAsync() => ValueTask.CompletedTask;
}

/// <summary>What the connections of this PC are, for §16.5: each with its fingerprint and Windows' category.</summary>
public interface ISuperDropNetworks
{
    IReadOnlyList<SuperDropWindowsLink> Read();
    /// <summary>"offline" text for the test state: what the source stands in as.</summary>
    string Describe();
}

/// <summary>
/// <b>Only with <c>SE_E2E=1</c></b>: the networks are what <c>SE_SUPERDROP_NETWORK_ID</c> says (<see cref="SuperDropFakeNetworks"/>), or what the file
/// <c>&lt;user data&gt;\superdrop\e2e-network-id</c> says once it exists (an empty file is a connection that cannot be told).
/// </summary>
public sealed class SuperDropFakeNetworkSource(string userData, string? fromEnvironment) : ISuperDropNetworks
{
    private string? Text()
    {
        var file = Path.Combine(userData, "superdrop", "e2e-network-id");
        try { if (File.Exists(file)) return File.ReadAllText(file); } catch (IOException) { }
        return fromEnvironment;
    }

    public IReadOnlyList<SuperDropWindowsLink> Read() => SuperDropFakeNetworks.Parse(Text());
    public string Describe() => Text() ?? SuperDropFakeNetworks.Default;
}

/// <summary>
/// The connections of this PC, read the way Windows keeps them: every adapter that is up, is Ethernet or Wi-Fi and has a gateway (never the
/// Hyper-V / WSL virtual switches), the gateway's hardware address from the ARP table, and the network's category (Public / Private / Domain) from
/// the profile Windows saved for that gateway. A category that cannot be read counts as Public (§16.5). Nothing is written, nothing is asked.
/// </summary>
public sealed class SuperDropWindowsNetworks : ISuperDropNetworks
{
    [System.Runtime.InteropServices.DllImport("iphlpapi.dll", ExactSpelling = true)]
    private static extern int SendARP(uint destination, uint source, byte[] mac, ref int length);

    public string Describe() => "windows";

    public IReadOnlyList<SuperDropWindowsLink> Read()
    {
        var links = new List<SuperDropWindowsLink>();
        try
        {
            var categories = Categories();
            foreach (var adapter in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (adapter.OperationalStatus != OperationalStatus.Up) continue;
                if (adapter.NetworkInterfaceType is not (NetworkInterfaceType.Ethernet or NetworkInterfaceType.Wireless80211 or NetworkInterfaceType.GigabitEthernet)) continue;
                var text = adapter.Name + " " + adapter.Description;
                if (text.Contains("vEthernet", StringComparison.OrdinalIgnoreCase) || text.Contains("Hyper-V", StringComparison.OrdinalIgnoreCase)
                    || text.Contains("WSL", StringComparison.OrdinalIgnoreCase) || text.Contains("VirtualBox", StringComparison.OrdinalIgnoreCase)
                    || text.Contains("VMware", StringComparison.OrdinalIgnoreCase)) continue;
                var properties = adapter.GetIPProperties();
                var gateway = properties.GatewayAddresses.FirstOrDefault(g => g.Address.AddressFamily == AddressFamily.InterNetwork && !g.Address.Equals(IPAddress.Any))?.Address;
                var wired = adapter.NetworkInterfaceType != NetworkInterfaceType.Wireless80211;
                var addresses = properties.UnicastAddresses.Where(a => a.Address.AddressFamily == AddressFamily.InterNetwork).Select(a => a.Address.ToString()).ToList();
                var mac = gateway is null ? null : GatewayMac(gateway);
                var link = SuperDropNetworkFingerprint.Link(new SuperDropNetworkInputs(gateway?.ToString(), mac, wired, addresses));
                bool? isPublic = mac is not null && categories.TryGetValue(mac, out var category) ? category == 0 : null;
                links.Add(new SuperDropWindowsLink(link, isPublic));
            }
        }
        catch (Exception e) when (e is NetworkInformationException or UnauthorizedAccessException or System.Security.SecurityException) { }
        return links;
    }

    private static string? GatewayMac(IPAddress gateway)
    {
        try
        {
            var mac = new byte[6];
            var length = mac.Length;
            var destination = BitConverter.ToUInt32(gateway.GetAddressBytes(), 0);
            return SendARP(destination, 0, mac, ref length) == 0 && length == 6 ? string.Join(':', mac.Select(b => b.ToString("x2"))) : null;
        }
        catch (Exception e) when (e is DllNotFoundException or EntryPointNotFoundException) { return null; }
    }

    /// <summary>Gateway hardware address → category (0 Public, 1 Private, 2 Domain) from <c>NetworkList\Signatures</c> and <c>Profiles</c>.</summary>
    private static Dictionary<string, int> Categories()
    {
        var result = new Dictionary<string, int>();
        try
        {
            using var root = Microsoft.Win32.RegistryKey.OpenBaseKey(Microsoft.Win32.RegistryHive.LocalMachine, Microsoft.Win32.RegistryView.Registry64);
            using var list = root.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion\NetworkList");
            if (list is null) return result;
            foreach (var kind in new[] { "Unmanaged", "Managed" })
            {
                using var signatures = list.OpenSubKey(@"Signatures\" + kind);
                if (signatures is null) continue;
                foreach (var name in signatures.GetSubKeyNames())
                {
                    using var signature = signatures.OpenSubKey(name);
                    if (signature?.GetValue("DefaultGatewayMac") is not byte[] { Length: 6 } mac || signature.GetValue("ProfileGuid") is not string guid) continue;
                    using var profile = list.OpenSubKey(@"Profiles\" + guid);
                    if (profile?.GetValue("Category") is int category) result[string.Join(':', mac.Select(b => b.ToString("x2")))] = category;
                }
            }
        }
        catch (Exception e) when (e is System.Security.SecurityException or UnauthorizedAccessException or IOException) { }
        return result;
    }

    /// <summary>The IPv4 addresses another computer can use to reach this one (Ethernet and Wi-Fi, never loopback or tunnels; §19.4).</summary>
    public static IReadOnlyList<string> LocalAddresses()
    {
        try
        {
            var adapters = NetworkInterface.GetAllNetworkInterfaces()
                .Where(a => a.OperationalStatus == OperationalStatus.Up
                    && a.NetworkInterfaceType is NetworkInterfaceType.Ethernet or NetworkInterfaceType.Wireless80211 or NetworkInterfaceType.GigabitEthernet)
                .Where(a => !(a.Name + a.Description).Contains("vEthernet", StringComparison.OrdinalIgnoreCase) && !(a.Name + a.Description).Contains("WSL", StringComparison.OrdinalIgnoreCase))
                .SelectMany(a => a.GetIPProperties().UnicastAddresses
                    .Where(u => u.Address.AddressFamily == AddressFamily.InterNetwork).Select(u => (a.Name, u.Address.ToString())));
            return SuperDropLocalAddresses.Choose(adapters);
        }
        catch (NetworkInformationException) { return []; }
    }
}
