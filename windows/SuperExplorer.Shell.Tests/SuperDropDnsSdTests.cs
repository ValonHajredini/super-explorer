using System.Net;
using System.Text;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

public class SuperDropDnsSdTests
{
    [Fact]
    public void TxtBytesSplitIntoKeysAndValuesAndBackExactly()
    {
        var id = SuperDropIdentity.Generate().Id;
        var hello = SuperDropHello.Create(id, "Büro-PC ✓ 日本", SuperDropOS.Windows, null, appVersion: "0.9.4");
        var txt = hello.ToTxt();
        var (keys, values) = SuperDropDnsSdTransport.SplitTxt(txt)!.Value;
        Assert.Equal(keys.Length, values.Length);
        Assert.Contains("id", keys);
        Assert.Equal(txt, SuperDropDnsSdTransport.JoinTxt(keys, values));
        Assert.True(SuperDropHello.Decode(SuperDropDnsSdTransport.JoinTxt(keys, values)).IsHello);
    }

    [Fact]
    public void ABytesValueThatIsNotUtf8CannotBeCarriedAndIsSaidSo()
    {
        byte[] txt = [4, (byte)'x', (byte)'=', 0xFF, 0xFE];
        Assert.Null(SuperDropDnsSdTransport.SplitTxt(txt));
        Assert.Null(SuperDropDnsSdTransport.SplitTxt([5, (byte)'a', (byte)'=']));
    }

    [Fact]
    public void VirtualAdaptersAreNeitherRoadsNorAddresses()
    {
        var hyperV = new byte[] { 0x00, 0x15, 0x5D, 1, 2, 3 };
        Assert.True(SuperDropAdapters.LooksVirtual("vEthernet (Default Switch)", "Hyper-V Virtual Ethernet Adapter", System.Net.NetworkInformation.NetworkInterfaceType.Ethernet, hyperV));
        Assert.True(SuperDropAdapters.LooksVirtual("Ethernet 3", "Anything", System.Net.NetworkInformation.NetworkInterfaceType.Ethernet, hyperV)); // by MAC alone
        Assert.True(SuperDropAdapters.LooksVirtual("Loopback", "x", System.Net.NetworkInformation.NetworkInterfaceType.Loopback, []));
        Assert.False(SuperDropAdapters.LooksVirtual("Ethernet", "Realtek PCIe GbE Family Controller", System.Net.NetworkInformation.NetworkInterfaceType.Ethernet, new byte[] { 0x3C, 0x7C, 0x3F, 1, 2, 3 }));
        var virtualSwitch = new SuperDropAdapter(5, "a", "vEthernet", "Hyper-V", SuperDropRoadKind.Cable, true, false, true, [IPAddress.Parse("172.20.0.1")], []);
        var gatewayLess = new SuperDropAdapter(6, "b", "Ethernet", "Realtek", SuperDropRoadKind.Cable, false, false, true, [IPAddress.Parse("10.0.0.2")], []);
        var wifiNoGateway = new SuperDropAdapter(7, "c", "Wi-Fi", "Intel", SuperDropRoadKind.Wifi, false, false, true, [IPAddress.Parse("10.1.0.2")], []);
        var wifi = wifiNoGateway with { Index = 8, Id = "d", HasGateway = true, Ipv4 = [IPAddress.Parse("192.168.1.9")] };
        Assert.False(virtualSwitch.IsRoad);
        Assert.True(gatewayLess.IsRoad); // a real cable between two computers has no gateway
        Assert.False(wifiNoGateway.IsRoad);
        Assert.True(wifi.IsRoad);
        Assert.Equal(["10.0.0.2", "192.168.1.9"], SuperDropAdapters.LanAddresses([virtualSwitch, gatewayLess, wifiNoGateway, wifi]));
    }

    [Fact]
    public void TheAdaptersOfThisPcReadWithoutTroubleAndNoVirtualOneIsARoad()
    {
        var adapters = SuperDropAdapters.Read();
        Assert.All(adapters.Where(a => a.IsVirtual), a => Assert.False(a.IsRoad));
    }

    /// <summary>
    /// The real check, once, by hand: <c>SE_REAL_MDNS=1</c> (and <c>SE_REAL_MDNS_OUT=&lt;file&gt;</c> for the report). Registers a throwaway identity named "Super Drop test" with the system's DNS-SD for a few
    /// seconds, browses, withdraws, and writes what it measured. Connects to nobody; reports foreign services only as a count and whether their TXT decodes as a hello.
    /// </summary>
    [Fact]
    public async Task TheRealSystemCarriesTheBytesAndSaysGoodbye()
    {
        if (Environment.GetEnvironmentVariable("SE_REAL_MDNS") != "1") return;
        var report = new StringBuilder();
        void Say(string line) { lock (report) report.AppendLine(line); }
        var me = SuperDropIdentity.Generate();
        var hello = SuperDropHello.Create(me.Id, "Super Drop test", SuperDropOS.Windows, null);
        var txt = hello.ToTxt().ToList();
        // evidence for arbitrary UTF-8: one extra entry the hello reader ignores
        var extra = Encoding.UTF8.GetBytes("x=é✓日本");
        txt.Add((byte)extra.Length);
        txt.AddRange(extra);
        var wanted = txt.ToArray();

        await using var transport = new SuperDropDnsSdTransport();
        var found = new Dictionary<string, SuperDropFoundService>();
        var goneNames = new List<(string Name, DateTime At)>();
        var foreign = new HashSet<string>();
        var foreignHello = 0;
        transport.Trace += line => Say("  trace " + line);
        transport.Found += s =>
        {
            lock (found) found[s.ServiceName] = s;
            if (s.ServiceName != me.Id.InstanceName)
            {
                lock (foreign) { if (foreign.Add(s.ServiceName) && SuperDropHello.Decode(s.Txt).IsHello) foreignHello++; }
            }
        };
        transport.Gone += n => { lock (goneNames) goneNames.Add((n, DateTime.UtcNow)); };
        transport.StartBrowsing();
        await transport.AnnounceAsync(me.Id, wanted, 45871);
        Say($"announced {me.Id.InstanceName} host={transport.AnnouncedHost} status={transport.Status}");

        var until = DateTime.UtcNow.AddSeconds(12);
        while (DateTime.UtcNow < until) { lock (found) { if (found.ContainsKey(me.Id.InstanceName)) break; } await Task.Delay(100); }
        SuperDropFoundService? own;
        lock (found) found.TryGetValue(me.Id.InstanceName, out own);
        Say("own service found: " + (own is not null));
        if (own is not null)
        {
            Say("txt identical bytes: " + own.Txt.SequenceEqual(wanted));
            Say("txt decodes as hello: " + SuperDropHello.Decode(own.Txt).IsHello);
            Say("endpoints: " + string.Join(" | ", own.Endpoints.Select(e => $"{e.Address} port={e.Port} road={e.Road} if={e.InterfaceId}")));
            Say("srv host reported: " + string.Join(",", transport.ResolvedHosts.Where(p => p.Key == me.Id.InstanceName).Select(p => p.Value)));
        }
        await Task.Delay(3000); // a few more seconds of browsing for foreign services
        lock (foreign) Say($"foreign services seen: {foreign.Count}; txt decodes as a hello: {foreignHello}");

        var withdrawn = DateTime.UtcNow;
        await transport.WithdrawAsync();
        var goodbye = false;
        until = DateTime.UtcNow.AddSeconds(15);
        while (DateTime.UtcNow < until)
        {
            lock (goneNames) { if (goneNames.Any(g => g.Name == me.Id.InstanceName)) { goodbye = true; break; } }
            await Task.Delay(100);
        }
        lock (goneNames) Say("goodbye observed within 15 s: " + goodbye + (goodbye ? $" after {(goneNames.First(g => g.Name == me.Id.InstanceName).At - withdrawn).TotalSeconds:F1} s" : ""));
        if (Environment.GetEnvironmentVariable("SE_REAL_MDNS_OUT") is { Length: > 0 } path) File.WriteAllText(path, report.ToString());
        Assert.NotNull(own);
        Assert.Equal(wanted, own!.Txt);
    }

    /// <summary>Opt-in (<c>SE_REAL_MDNS=1</c>): the host query (DnsQueryEx, multicast only, one interface) against this PC's own announced host name, a few seconds.</summary>
    [Fact]
    public async Task TheRealHostQueryFindsThisPcsOwnAddressOnTheRoadInterface()
    {
        if (Environment.GetEnvironmentVariable("SE_REAL_MDNS") != "1") return;
        var me = SuperDropIdentity.Generate();
        var hello = SuperDropHello.Create(me.Id, "Super Drop test", SuperDropOS.Windows, null);
        await using var transport = new SuperDropDnsSdTransport();
        await transport.AnnounceAsync(me.Id, hello.ToTxt(), 45871);
        await Task.Delay(1500);
        var road = SuperDropAdapters.Read().First(a => a.IsRoad);
        using var api = new SuperDropWindnsApi();
        var done = new TaskCompletionSource<IReadOnlyList<IPAddress>>();
        var started = DateTime.UtcNow;
        api.ResolveHost(transport.AnnouncedHost, road.Index, a => done.TrySetResult(a));
        var answer = await Task.WhenAny(done.Task, Task.Delay(5000)) == done.Task ? done.Task.Result : [];
        var line = $"host query {transport.AnnouncedHost} if={road.Index}: {string.Join(",", answer)} after {(DateTime.UtcNow - started).TotalMilliseconds:F0} ms";
        if (Environment.GetEnvironmentVariable("SE_REAL_MDNS_OUT") is { Length: > 0 } path) File.WriteAllText(path, line);
        await transport.WithdrawAsync();
        Assert.NotEmpty(answer); // the system answers its own name from its local table (every address, Hyper-V included, whatever the interface): the answer is judged by BuildEndpoints, so only the road address counts
    }
}
