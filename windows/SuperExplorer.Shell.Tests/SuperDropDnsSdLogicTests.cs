using System.Net;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

/// <summary>The DNS-SD transport against a fake of the system's four calls: what it makes of an answer, and how it asks again when an answer is on the wrong interface or does not come.</summary>
public class SuperDropDnsSdLogicTests
{
    private const string Type = "_sxnearby._tcp.local";
    private static readonly SuperDropAdapter Wifi = new(9, "{WIFI}", "Wi-Fi", "Realtek", SuperDropRoadKind.Wifi, false, true, true, [IPAddress.Parse("192.168.178.145")], [IPAddress.Parse("192.168.178.1")])
    { Prefixes = [(IPAddress.Parse("192.168.178.145"), 24), (IPAddress.Parse("fe80::7670:dd90:9a88:a692"), 64)] };
    private static readonly SuperDropAdapter HyperV = new(21, "{HV}", "vEthernet (Default Switch)", "Hyper-V Virtual Ethernet Adapter", SuperDropRoadKind.Cable, true, false, true, [IPAddress.Parse("172.28.160.1")], [])
    { Prefixes = [(IPAddress.Parse("172.28.160.1"), 20), (IPAddress.Parse("fe80::9490:f3f3:1ff6:9681"), 64)] };
    private static readonly SuperDropAdapter Cable = new(3, "{ETH}", "Ethernet", "Intel", SuperDropRoadKind.Cable, false, false, true, [IPAddress.Parse("10.0.0.2")], [])
    { Prefixes = [(IPAddress.Parse("10.0.0.2"), 24)] };

    private static string Fqdn(string label) => label + "." + Type;

    private sealed class FakeApi : ISuperDropDnsSdApi
    {
        public event Action<IReadOnlyList<DnsRecord>>? Browsed;
        public readonly List<(string Name, int Interface, DateTime At)> Resolves = [];
        public Func<string, int, int, DnsResolveAnswer?>? Answer; // (name, interface, nth ask) -> answer, or null = never calls back
        public List<IReadOnlyList<DnsRegistration>> Registrations = [];
        public uint RegisterStatus;
        public int Deregisters;
        public void Say(params DnsRecord[] records) => Browsed?.Invoke(records);
        public event Action<uint>? Registered;
        public void RaiseRegistered(uint status) => Registered?.Invoke(status);
        public Func<string, int, IReadOnlyList<IPAddress>?>? HostAnswer;
        public readonly List<(string Host, int Interface)> HostQueries = [];
        public void ResolveHost(string host, int interfaceIndex, Action<IReadOnlyList<IPAddress>> done)
        {
            lock (HostQueries) HostQueries.Add((host, interfaceIndex));
            var a = HostAnswer?.Invoke(host, interfaceIndex);
            if (a is not null) _ = Task.Run(() => done(a));
        }
        public int Browses;
        public uint Browse(string serviceType) { Interlocked.Increment(ref Browses); return 0; }
        public void CancelBrowse() { }
        public void Resolve(string instanceFqdn, int interfaceIndex, Action<DnsResolveAnswer> done)
        {
            int nth;
            lock (Resolves) { Resolves.Add((instanceFqdn, interfaceIndex, DateTime.UtcNow)); nth = Resolves.Count; }
            var answer = Answer?.Invoke(instanceFqdn, interfaceIndex, nth);
            if (answer is not null) _ = Task.Run(() => done(answer));
        }
        public uint Register(IReadOnlyList<DnsRegistration> registrations)
        {
            lock (Registrations) Registrations.Add(registrations);
            return registrations.Any(r => r.InterfaceIndex != 0) ? RegisterStatus : 0;
        }
        public void Deregister() => Deregisters++;
        public void Dispose() { }
    }

    private static SuperDropDnsSdTransport Make(FakeApi api, params SuperDropAdapter[] adapters) =>
        new(api, "PC-ONE", TimeSpan.FromMinutes(5), [TimeSpan.FromMilliseconds(30), TimeSpan.FromMilliseconds(60)], () => adapters, TimeSpan.FromMilliseconds(200));

    private static byte[] Txt(string name = "Anna") => SuperDropHello.Create(SuperDropIdentity.Generate().Id, name, SuperDropOS.Mac).ToTxt();

    private static DnsRecord[] Full(string label, string host, int port, byte[] txt, params string[] addresses) => Chain(label, host, port, txt, 60, true, addresses);

    private static DnsRecord[] Chain(string label, string host, int port, byte[] txt, uint ttl, bool withPtr, params string[] addresses)
    {
        var strings = txt.Length == 0 ? [] : SplitStrings(txt);
        var list = new List<DnsRecord>
        {
            new(DnsRecord.Srv, Fqdn(label), ttl) { Target = host, Port = port },
            new(DnsRecord.Txt, Fqdn(label), ttl) { Strings = strings },
        };
        if (withPtr) list.Insert(0, new DnsRecord(DnsRecord.Ptr, Type, 60) { Target = Fqdn(label) });
        foreach (var a in addresses) list.Add(new DnsRecord(a.Contains(':') ? DnsRecord.Aaaa : DnsRecord.A, host, ttl) { Address = IPAddress.Parse(a) });
        return [.. list];
    }

    private static List<string> SplitStrings(byte[] txt)
    {
        var (keys, values) = SuperDropDnsSdTransport.SplitTxt(txt)!.Value;
        return keys.Select((k, i) => k + "=" + values[i]).ToList();
    }

    private sealed class Collector
    {
        public readonly List<SuperDropFoundService> Found = [];
        public readonly List<string> Gone = [];
        public Collector(ISuperDropTransport t) { t.Found += s => { lock (Found) Found.Add(s); }; t.Gone += g => { lock (Gone) Gone.Add(g); }; }
        public async Task<SuperDropFoundService> First(string label)
        {
            var until = DateTime.UtcNow.AddSeconds(5);
            while (DateTime.UtcNow < until) { lock (Found) { var f = Found.FirstOrDefault(s => s.ServiceName == label); if (f is not null) return f; } await Task.Delay(10); }
            throw new TimeoutException("not found " + label);
        }
    }

    [Fact]
    public async Task AWholeAnswerIsEnoughAndAVirtualSwitchsAddressIsLeftOut()
    {
        var api = new FakeApi();
        await using var t = Make(api, Wifi, HyperV, Cable);
        var seen = new Collector(t);
        var txt = Txt();
        api.Say(Full("SD-MAC1", "Annas-Mac.local", 45871, txt, "172.28.160.77", "192.168.178.20", "fe80::1c3a:aaaa:bbbb:cccc"));
        var found = await seen.First("SD-MAC1");
        Assert.Equal(txt, found.Txt);
        Assert.Equal(0, api.Resolves.Count); // no resolve was needed
        Assert.Equal("192.168.178.20", found.Endpoints[0].Address.ToString()); // IPv4 first
        Assert.Equal(SuperDropRoadKind.Wifi, found.Endpoints[0].Road);
        Assert.DoesNotContain(found.Endpoints, e => e.Address.ToString().StartsWith("172.28"));
        var v6 = found.Endpoints.Where(e => e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetworkV6).ToList();
        Assert.Equal([9, 3], v6.Select(e => (int)e.Address.ScopeId).OrderByDescending(x => x).ToArray()); // the scope of each road, never of the virtual switch
    }

    [Fact]
    public void EndpointsAreJudgedByTheNetworksOfThisPc()
    {
        var all = new[] { Wifi, HyperV, Cable };
        var endpoints = SuperDropDnsSdTransport.BuildEndpoints(
            [IPAddress.Parse("127.0.0.1"), IPAddress.Parse("224.0.0.251"), IPAddress.Parse("172.28.160.5"), IPAddress.Parse("10.0.0.9"), IPAddress.Parse("192.168.178.30"), IPAddress.Parse("203.0.113.9"),
                IPAddress.Parse("fe80::9490:f3f3:1ff6:9681"), IPAddress.Parse("fe80::7670:dd90:9a88:a692")], 45871, all);
        Assert.Equal(["10.0.0.9", "192.168.178.30", "203.0.113.9"], endpoints.Where(e => e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork).Select(e => e.Address.ToString()).Order(StringComparer.Ordinal).ToArray());
        Assert.Equal(SuperDropRoadKind.Cable, endpoints.First(e => e.Address.ToString() == "10.0.0.9").Road);
        Assert.Equal(SuperDropRoadKind.Other, endpoints.First(e => e.Address.ToString() == "203.0.113.9").Road);
        // our own Hyper-V link-local is dropped; our own Wi-Fi link-local keeps its own scope
        var v6 = endpoints.Where(e => e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetworkV6).ToList();
        Assert.Single(v6);
        Assert.Equal(9, (int)v6[0].Address.ScopeId);
    }

    [Fact]
    public async Task APtrAloneIsResolvedOnEveryRoadInterfaceNeverOnAnyAndAskedAgainUntilItWorks()
    {
        var api = new FakeApi();
        api.Answer = (name, index, nth) =>
        {
            if (nth <= 2) return null; // the first round: nothing answers at all (a lost answer)
            if (nth == 3) return new DnsResolveAnswer(0, 21, "Annas-Mac.local", 45871, ["v"], ["1"], IPAddress.Parse("172.28.160.77"), null); // the system answered on a Hyper-V interface
            if (nth == 4) return new DnsResolveAnswer(9501, 3, "", 0, [], [], null, null); // a failure on the cable
            return index == 9 ? new DnsResolveAnswer(0, 9, "Annas-Mac.local", 45871, ["v", "id"], ["1", "X"], IPAddress.Parse("192.168.178.20"), null) : null;
        };
        await using var t = Make(api, Wifi, HyperV, Cable);
        var seen = new Collector(t);
        api.Say(new DnsRecord(DnsRecord.Ptr, Type, 60) { Target = Fqdn("SD-MAC2") });
        var found = await seen.First("SD-MAC2");
        Assert.Equal("192.168.178.20", found.Endpoints[0].Address.ToString());
        Assert.Equal(SuperDropRoadKind.Wifi, found.Endpoints[0].Road);
        lock (api.Resolves)
        {
            Assert.All(api.Resolves, r => Assert.Contains(r.Interface, new[] { 9, 3 })); // road interfaces only: never "any" (0), never the virtual switch
            Assert.True(api.Resolves.Count >= 5);
            Assert.Contains(api.Resolves, r => r.Interface == 3);
        }
    }

    [Fact]
    public async Task ATimedOutResolveDoesNotBlockTheNextAndAServiceSeenAgainIsNotLost()
    {
        var api = new FakeApi();
        var asks = 0;
        api.Answer = (name, index, nth) => Interlocked.Increment(ref asks) < 4 ? null : new DnsResolveAnswer(0, index, "h.local", 45871, ["v"], ["1"], IPAddress.Parse("192.168.178.20"), null);
        await using var t = Make(api, Wifi);
        var seen = new Collector(t);
        var ptr = new DnsRecord(DnsRecord.Ptr, Type, 60) { Target = Fqdn("SD-MAC3") };
        api.Say(ptr);
        for (var i = 0; i < 6; i++) { await Task.Delay(40); api.Say(ptr); } // seen again and again while the resolves run
        await seen.First("SD-MAC3");
        lock (seen.Found) Assert.Single(seen.Found.Where(f => f.ServiceName == "SD-MAC3")); // once, not once per sighting
        lock (api.Resolves) Assert.True(api.Resolves.Count >= 4); // three timeouts and then the one that worked
    }

    [Fact]
    public async Task AGoodbyeRemovesTheServiceAndStopsTheAsking()
    {
        var api = new FakeApi();
        await using var t = Make(api, Wifi);
        var seen = new Collector(t);
        api.Say(Full("SD-MAC4", "h.local", 45871, Txt(), "192.168.178.20"));
        await seen.First("SD-MAC4");
        api.Say(new DnsRecord(DnsRecord.Ptr, Type, 0) { Target = Fqdn("SD-MAC4") });
        Assert.Contains("SD-MAC4", seen.Gone);
        var before = api.Resolves.Count;
        await Task.Delay(150);
        Assert.Equal(before, api.Resolves.Count);
        api.Say(new DnsRecord(DnsRecord.Ptr, Type, 60) { Target = Fqdn("SD-MAC5") });
        api.Say(new DnsRecord(DnsRecord.Ptr, Type, 0) { Target = Fqdn("SD-MAC5") }); // gone while its resolve loop runs
        await Task.Delay(300);
        var after = api.Resolves.Count;
        await Task.Delay(300);
        Assert.Equal(after, api.Resolves.Count);
    }

    [Fact]
    public async Task OnlyAnAddressOnAVirtualSwitchIsNoComputerAndIsAskedAboutAgain()
    {
        var api = new FakeApi();
        var late = 0;
        api.Answer = (name, index, nth) => new DnsResolveAnswer(0, index, "h.local", 45871, ["v"], ["1"], Interlocked.Increment(ref late) < 3 ? IPAddress.Parse("172.28.160.77") : IPAddress.Parse("192.168.178.20"), null);
        await using var t = Make(api, Wifi, HyperV);
        var seen = new Collector(t);
        api.Say(Full("SD-MAC6", "h.local", 45871, Txt(), "172.28.160.77")); // the answer's only address is on the virtual switch
        var found = await seen.First("SD-MAC6");
        Assert.Equal("192.168.178.20", found.Endpoints[0].Address.ToString());
        Assert.True(api.Resolves.Count >= 3);
    }

    [Fact]
    public void OneRegistrationPerRoadWithItsOwnAddressAndNeverTheVirtualOnes()
    {
        var plan = SuperDropDnsSdTransport.PlanRegistrations(Fqdn("SD-ME"), "PC-ONE.local", 45871, ["v"], ["1"], [Wifi, HyperV, Cable]);
        Assert.Equal([(9, "192.168.178.145"), (3, "10.0.0.2")], plan.Select(p => (p.InterfaceIndex, p.V4!.ToString())).ToArray());
        Assert.All(plan, p => Assert.Equal("PC-ONE.local", p.Host));
        var none = SuperDropDnsSdTransport.PlanRegistrations(Fqdn("SD-ME"), "PC-ONE.local", 45871, ["v"], ["1"], [HyperV]);
        Assert.Equal(0, Assert.Single(none).InterfaceIndex); // no road known: one registration on every interface, as before
    }

    [Fact]
    public async Task AnnouncingFallsBackToEveryInterfaceWhenThePerRoadRegistrationIsRefused()
    {
        var api = new FakeApi { RegisterStatus = 87 };
        await using var t = Make(api, Wifi);
        var id = SuperDropIdentity.Generate().Id;
        await t.AnnounceAsync(id, Txt(), 45871);
        Assert.Equal(2, api.Registrations.Count);
        Assert.Equal(9, api.Registrations[0][0].InterfaceIndex);
        Assert.Equal(0, api.Registrations[1][0].InterfaceIndex);
        Assert.True(t.Status.Announcing);
        Assert.Equal("PC-ONE.local", api.Registrations[0][0].Host);
    }

    private static async Task Until(Func<bool> condition)
    {
        var until = DateTime.UtcNow.AddSeconds(5);
        while (DateTime.UtcNow < until && !condition()) await Task.Delay(10);
        Assert.True(condition());
    }

    [Fact]
    public async Task AComputerThatChangesItsPortAndNameIsReportedAgainWithNothingOfTheOld()
    {
        var api = new FakeApi();
        await using var t = Make(api, Wifi);
        var seen = new Collector(t);
        var a = Txt("Anna");
        var b = Txt("Anna Neu");
        api.Say(Full("SD-MAC7", "h.local", 45871, a, "192.168.178.20"));
        await seen.First("SD-MAC7");
        api.Say(Full("SD-MAC7", "h.local", 45900, b, "192.168.178.20")); // no goodbye in between: the listener was recreated
        await Until(() => { lock (seen.Found) return seen.Found.Count == 2; });
        var now = seen.Found[1];
        Assert.Equal(b, now.Txt);
        var endpoint = Assert.Single(now.Endpoints.Where(e => e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork));
        Assert.Equal(45900, endpoint.Port);
        Assert.DoesNotContain(now.Endpoints, e => e.Port == 45871); // replaced, never merged
    }

    [Fact]
    public async Task TwoPortsInOneAnswerOfferTheNewestFirstAndKeepTheOtherAsSecond()
    {
        var api = new FakeApi();
        await using var t = Make(api, Wifi);
        var seen = new Collector(t);
        var txt = Txt();
        // a cached copy (ttl 25) next to the fresh announcement (ttl 60)
        var records = Chain("SD-MAC8", "h.local", 45871, txt, 25, true, "192.168.178.20").Concat(Chain("SD-MAC8", "h.local", 45900, txt, 60, false, "192.168.178.20")).ToArray();
        api.Say(records);
        var found = await seen.First("SD-MAC8");
        var v4 = found.Endpoints.Where(e => e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork).ToList();
        Assert.Equal([45900, 45871], v4.Select(e => e.Port).ToArray());
    }

    [Fact]
    public async Task AnOlderCachedCopyOfAChangedRecordDoesNotWinOverTheNewerOne()
    {
        var api = new FakeApi();
        await using var t = Make(api, Wifi);
        var seen = new Collector(t);
        var oldTxt = Txt("Old");
        var newTxt = Txt("New");
        api.Say(Full("SD-MAC9", "h.local", 45900, newTxt, "192.168.178.20"));
        await seen.First("SD-MAC9");
        // the cache hands back the record the computer had before it changed: aged, so with less life left than the fresh one
        api.Say(Chain("SD-MAC9", "h.local", 45871, oldTxt, 20, true, "192.168.178.20"));
        await Task.Delay(100);
        var last = seen.Found[^1];
        Assert.Equal(newTxt, last.Txt);
        Assert.Equal(45900, last.Endpoints[0].Port); // the old port may be second, never first
    }

    [Fact]
    public async Task ANewAddressOnTheSameRoadReplacesTheOldOne()
    {
        var api = new FakeApi();
        await using var t = Make(api, Wifi);
        var seen = new Collector(t);
        var txt = Txt();
        api.Say(Full("SD-MAC10", "h.local", 45871, txt, "192.168.178.20"));
        await seen.First("SD-MAC10");
        api.Say(Full("SD-MAC10", "h.local", 45871, txt, "192.168.178.31")); // DHCP gave it another
        await Until(() => { lock (seen.Found) return seen.Found.Count == 2; });
        Assert.Equal(["192.168.178.31"], seen.Found[1].Endpoints.Select(e => e.Address.ToString()).ToArray());
    }

    [Fact]
    public async Task WhatNoBrowseOfACycleHeardIsDroppedWithoutAGoodbyeAndTheRestIsReportedAgain()
    {
        var api = new FakeApi();
        var adapters = new[] { Wifi, Cable };
        await using var t = new SuperDropDnsSdTransport(api, "PC-ONE", TimeSpan.FromMilliseconds(150), [TimeSpan.FromMilliseconds(30)], () => adapters, TimeSpan.FromMilliseconds(200), TimeSpan.FromMilliseconds(60));
        var seen = new Collector(t);
        t.StartBrowsing();
        var txt = Txt();
        api.Say(Full("SD-MAC11", "h.local", 45871, txt, "192.168.178.20", "10.0.0.7")); // heard over Wi-Fi and the cable
        await seen.First("SD-MAC11");
        Assert.Equal(2, seen.Found[0].Endpoints.Count(e => e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork));
        await Until(() => api.Browses >= 2);                     // the next cycle starts
        api.Say(Full("SD-MAC11", "h.local", 45871, txt, "192.168.178.20")); // the cable is gone: only Wi-Fi is heard now
        await Until(() => { lock (seen.Found) return seen.Found.Count >= 2; });
        Assert.Equal(["192.168.178.20"], seen.Found[^1].Endpoints.Where(e => e.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork).Select(e => e.Address.ToString()).ToArray());
    }

    [Fact]
    public async Task SrvAndTxtWithoutAnAddressAreFollowedByAHostQueryOnEveryRoadInterface()
    {
        var api = new FakeApi();
        api.HostAnswer = (host, index) => index == 9 ? [IPAddress.Parse("192.168.178.44")] : index == 3 ? [] : null;
        await using var t = Make(api, Wifi, HyperV, Cable);
        var seen = new Collector(t);
        var txt = Txt();
        api.Say(Chain("SD-MAC12", "Annas-Mac.local", 45871, txt, 60, true)); // a Mac whose answer carried no A record
        var found = await seen.First("SD-MAC12");
        Assert.Equal("192.168.178.44", found.Endpoints[0].Address.ToString());
        Assert.Equal(45871, found.Endpoints[0].Port);
        Assert.Equal(txt, found.Txt);
        lock (api.HostQueries)
        {
            Assert.All(api.HostQueries, q => Assert.Equal("Annas-Mac.local", q.Host));
            Assert.All(api.HostQueries, q => Assert.Contains(q.Interface, new[] { 9, 3 })); // road interfaces only
        }
    }

    [Fact]
    public async Task ARefusedRegistrationIsSaidInWordsTriedAgainAndForgottenWhenItWorks()
    {
        var api = new FakeApi();
        await using var t = Make(api, Wifi);
        t.RegistrationRetryDelay = TimeSpan.FromMilliseconds(30);
        await t.AnnounceAsync(SuperDropIdentity.Generate().Id, Txt(), 45871);
        api.RaiseRegistered(9711); // say, a name conflict
        Assert.False(t.Status.Announcing);
        Assert.Contains("9711", t.Status.Problem);
        await Until(() => api.Registrations.Count >= 2); // asked again
        api.RaiseRegistered(0);
        Assert.True(t.Status.Announcing);
        Assert.Null(t.Status.Problem);
    }

    [Fact]
    public async Task TheLateAnswerOfAWithdrawnRegistrationIsNoFailure()
    {
        var api = new FakeApi();
        await using var t = Make(api, Wifi);
        await t.AnnounceAsync(SuperDropIdentity.Generate().Id, Txt(), 45871);
        await t.WithdrawAsync();
        api.RaiseRegistered(9701); // the system says the record it just removed does not exist
        Assert.Null(t.Status.Problem);
        Assert.Single(api.Registrations);
        // and a change of announcement while the old one's answer is still on its way
        await t.AnnounceAsync(SuperDropIdentity.Generate().Id, Txt(), 45872);
        api.RaiseRegistered(9701);
        Assert.Null(t.Status.Problem);
        Assert.True(t.Status.Announcing);
    }
}
