using System.Net;
using System.Net.NetworkInformation;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>One network adapter as Super Drop sees it (§15.1, §19.4). Read-only; never changes anything.</summary>
public sealed record SuperDropAdapter(
    int Index, string Id, string Name, string Description, SuperDropRoadKind Kind, bool IsVirtual, bool HasGateway, bool IsUp, IReadOnlyList<IPAddress> Ipv4, IReadOnlyList<IPAddress> Gateways)
{
    /// <summary>
    /// Is this a road (§15.1)? Up, not a virtual switch / VPN / tunnel / loopback, and either it has a gateway (a real network) or it is a real cable (two computers joined by a cable have no gateway).
    /// This PC has two Hyper-V adapters that look like Ethernet: they are neither roads, addresses nor networks.
    /// </summary>
    public bool IsRoad => IsUp && !IsVirtual && (HasGateway || Kind == SuperDropRoadKind.Cable);
}

public static class SuperDropAdapters
{
    private static readonly string[] VirtualWords =
    [
        "hyper-v", "vethernet", "virtual", "vmware", "virtualbox", "vbox", "wsl", "tap-", "tap ", "npcap", "loopback", "pseudo", "teredo", "isatap", "6to4", "wan miniport",
        "wintun", "wireguard", "tailscale", "zerotier", "docker", "container", "bluetooth", "kernel debug", "tunnel",
    ];

    /// <summary>Is the adapter a virtual switch, tunnel, VPN or similar by its name, description, type or MAC (Hyper-V's 00-15-5D)?</summary>
    public static bool LooksVirtual(string name, string description, NetworkInterfaceType type, byte[] mac)
    {
        if (type is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel or NetworkInterfaceType.Ppp or NetworkInterfaceType.Slip or NetworkInterfaceType.Unknown) return true;
        var text = (name + " " + description).ToLowerInvariant();
        if (VirtualWords.Any(text.Contains)) return true;
        return mac.Length == 6 && mac[0] == 0x00 && mac[1] == 0x15 && mac[2] == 0x5D;
    }

    public static SuperDropRoadKind KindOf(NetworkInterfaceType type) => type switch
    {
        NetworkInterfaceType.Ethernet or NetworkInterfaceType.Ethernet3Megabit or NetworkInterfaceType.FastEthernetT or NetworkInterfaceType.FastEthernetFx
            or NetworkInterfaceType.GigabitEthernet => SuperDropRoadKind.Cable,
        NetworkInterfaceType.Wireless80211 => SuperDropRoadKind.Wifi,
        _ => SuperDropRoadKind.Other,
    };

    /// <summary>Every adapter now. Blocking and cheap (one system call); a failure gives an empty list: "can't tell".</summary>
    public static IReadOnlyList<SuperDropAdapter> Read()
    {
        try
        {
            var list = new List<SuperDropAdapter>();
            foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
            {
                try
                {
                    var properties = nic.GetIPProperties();
                    var v4 = properties.GetIPv4Properties();
                    var index = v4?.Index ?? properties.GetIPv6Properties()?.Index ?? 0;
                    var addresses = properties.UnicastAddresses.Where(a => a.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork).Select(a => a.Address).ToList();
                    var gateways = properties.GatewayAddresses.Select(g => g.Address).Where(a => !IPAddress.Any.Equals(a) && !IPAddress.IPv6Any.Equals(a)).ToList();
                    var virtualAdapter = LooksVirtual(nic.Name, nic.Description, nic.NetworkInterfaceType, nic.GetPhysicalAddress().GetAddressBytes());
                    list.Add(new SuperDropAdapter(index, nic.Id, nic.Name, nic.Description, KindOf(nic.NetworkInterfaceType), virtualAdapter, gateways.Count > 0,
                        nic.OperationalStatus == OperationalStatus.Up, addresses, gateways));
                }
                catch (Exception e) when (e is NetworkInformationException or InvalidOperationException or PlatformNotSupportedException) { }
            }
            return list;
        }
        catch (Exception e) when (e is NetworkInformationException or InvalidOperationException or PlatformNotSupportedException) { return []; }
    }

    /// <summary>The adapter with this interface index, or null.</summary>
    public static SuperDropAdapter? ByIndex(IEnumerable<SuperDropAdapter> adapters, int index) => adapters.FirstOrDefault(a => a.Index == index);

    /// <summary>The LAN IPv4 addresses of this computer (§19.4): only adapters that are roads, through Core's one rule.</summary>
    public static IReadOnlyList<string> LanAddresses(IEnumerable<SuperDropAdapter> adapters)
    {
        var roads = adapters.Where(a => a.IsRoad).ToList();
        var pairs = roads.SelectMany(a => a.Ipv4.Select(ip => (a.Id, ip.ToString())));
        return SuperDropLocalAddresses.Choose(pairs);
    }
}
