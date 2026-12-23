using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>What <see cref="SuperDropRealCheck"/> saw. Nothing in it is a network's name, an address, a key or another computer's name.</summary>
public sealed record SuperDropRealCheckResult(
    string NetworkCategories, int Networks, int LanAddresses, bool Announcing, bool Browsing, string TransportKind, bool ListenerLoopbackOnly,
    string Firewall, int OthersWithTheTestName, int OtherComputers, string? Problem, double Seconds, string Events = "")
{
    public string ToJson() => JsonSerializer.Serialize(this);
}

/// <summary>
/// An opt-in look at the REAL composition (system DNS-SD, the real probes), for a throwaway identity and user-data folder: it announces "Super Drop test" with a
/// loopback-only listener, browses, and reports what it found for at most <c>seconds</c>. Nothing is connected to, no listener is opened outside loopback, no firewall
/// rule is touched, and everything is stopped before it returns. Run by <c>SE_REAL_MDNS=1</c> tests through the app's own executable (<c>--superdrop-real-check</c>).
/// </summary>
public static class SuperDropRealCheck
{
    public const string Argument = "--superdrop-real-check";
    public const string TestName = "Super Drop test";

    public static async Task<SuperDropRealCheckResult> RunAsync(string userData, int seconds)
    {
        var started = DateTime.UtcNow;
        seconds = Math.Clamp(seconds, 2, 10);
        string? problem = null;
        var adapters = SuperDropAdapters.Read();
        var networks = SuperDropProbes.ReadNetworks();
        var firewall = SuperDropProbes.ReadFirewall();
        var categories = string.Join(",", networks.Select(n => n.Category.ToString().ToLowerInvariant()).Order());
        var lan = SuperDropAdapters.LanAddresses(adapters).Count;

        var store = new SuperDropDpapiFileKeyStore(userData);
        var opened = SuperDropIdentity.Open(store, new SuperDropFixedHardwareIdentity("real-check-" + Guid.NewGuid().ToString("N")));
        if (opened.Identity is not { } identity) return new(categories, networks.Count, lan, false, false, "none", true, "unread", 0, 0, opened.Problem, 0);
        using var _ = identity;
        await using var listener = new SuperDropTlsListener(identity, new SuperDropTlsListenerOptions { LoopbackOnly = true });
        var transport = SuperDropComposition.Transport(isE2E: false, networkFolder: null);
        var seen = new Dictionary<string, SuperDropHello>();
        var events = new List<string>();
        if (transport is SuperDropDnsSdTransport dns) dns.Trace += line => { lock (events) events.Add(line); };
        transport.Found += found =>
        {
            if (SuperDropHello.Decode(found.Txt).Hello is { } hello && hello.Id != identity.Id) lock (seen) seen[found.ServiceName] = hello;
        };
        transport.Gone += name => { lock (seen) seen.Remove(name); };
        try
        {
            transport.StartBrowsing();
            var hello = SuperDropHello.Create(identity.Id, TestName, SuperDropOS.Windows);
            await transport.AnnounceAsync(identity.Id, hello.ToTxt(), listener.Port);
            var until = started.AddSeconds(seconds);
            while (DateTime.UtcNow < until) await Task.Delay(200);
            var status = transport.Status;
            problem = status.Problem;
            int others, same;
            lock (seen) { others = seen.Count; same = seen.Values.Count(h => h.Name == TestName); }
            return new(categories, networks.Count, lan, status.Announcing, status.Browsing, transport.GetType().Name, true, Describe(firewall), same, others, problem,
                (DateTime.UtcNow - started).TotalSeconds, Events: Summary(events));
        }
        finally
        {
            try { await transport.WithdrawAsync(); } catch (Exception e) when (e is not OutOfMemoryException) { }
            await transport.DisposeAsync();
        }
    }

    /// <summary>The kinds of events the system's DNS-SD gave, counted (what was registered, how many records came, how many resolves worked or failed): no names.</summary>
    private static string Summary(List<string> events)
    {
        lock (events)
            return string.Join("; ", events.GroupBy(e => e.Split(' ')[0]).Select(g => $"{g.Key}={g.Count()}")
                .Concat(events.Where(e => e.StartsWith("registered") || e.Contains("failed")).Distinct().Take(4))
                .Concat([$"distinctServices={events.Where(e => e.StartsWith("resolve")).Select(e => e.Split(' ')[1]).Distinct().Count()}",
                    $"roads={string.Join("/", events.Where(e => e.StartsWith("resolve") && e.Contains(" road=")).Select(e => e[(e.LastIndexOf("road=", StringComparison.Ordinal) + 5)..]).GroupBy(x => x).Select(g => g.Key + ":" + g.Count()))}",
                    $"ifs={string.Join("/", events.Where(e => e.Contains(" if=")).Select(e => e.Split(" if=")[1].Split(' ')[0]).GroupBy(x => x).Select(g => g.Key + ":" + g.Count()))}"]));
    }

    private static string Describe(SuperDropFirewallFacts f) =>
        f.Enabled is null ? "unread" : f.Enabled == false ? "off" : f.BlocksAllInbound == true ? "blocks-all" : f.BlockRuleForProgram == true ? "blocked" : "on";
}
