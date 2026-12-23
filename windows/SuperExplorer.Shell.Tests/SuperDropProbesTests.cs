using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using static SuperExplorer.Shell.SuperDrop.SuperDropProbes;

namespace SuperExplorer.Shell.Tests;

public class SuperDropProbesTests
{
    private const string Exe = @"C:\Program Files\Super Explorer\SuperExplorer.exe";

    [Fact]
    public void AnInboundBlockRuleForThisExeIsFoundWhateverTheCaseAndAnAllowRuleToo()
    {
        Assert.Equal(FirewallRuleVerdict.Blocks, RuleVerdict(Exe.ToUpperInvariant(), true, 1, 0x7FFFFFFF, 0, Exe, 2));
        Assert.Equal(FirewallRuleVerdict.Allows, RuleVerdict(Exe, true, 1, 2, 1, Exe, 2));
        Assert.Equal(FirewallRuleVerdict.Blocks, RuleVerdict(Exe, true, 1, 4 | 2, 0, Exe, 2)); // the private profile is in use
    }

    [Fact]
    public void RulesThatSayNothingAboutThisProgramHereAreIgnored()
    {
        Assert.Equal(FirewallRuleVerdict.NotAboutThisProgram, RuleVerdict(Exe, false, 1, 7, 0, Exe, 2)); // off
        Assert.Equal(FirewallRuleVerdict.NotAboutThisProgram, RuleVerdict(Exe, true, 2, 7, 0, Exe, 2));  // outbound
        Assert.Equal(FirewallRuleVerdict.NotAboutThisProgram, RuleVerdict(Exe, true, 1, 4, 0, Exe, 2));  // public only, we are on private
        Assert.Equal(FirewallRuleVerdict.NotAboutThisProgram, RuleVerdict(@"C:\other.exe", true, 1, 7, 0, Exe, 2));
        Assert.Equal(FirewallRuleVerdict.NotAboutThisProgram, RuleVerdict(null, true, 1, 7, 0, Exe, 2));
        Assert.Equal(FirewallRuleVerdict.NotAboutThisProgram, RuleVerdict("", true, 1, 7, 0, Exe, 2));
    }

    [Fact]
    public void TheRealProbesReadThisPcWithoutChangingAnythingOrFailing()
    {
        var adapters = SuperDropAdapters.Read();
        var networks = ReadNetworks();
        var links = ReadLinks(adapters, networks);
        _ = VpnActive(adapters);
        var firewall = ReadFirewall(Environment.ProcessPath);
        Assert.NotNull(firewall);
        if (Environment.GetEnvironmentVariable("SE_PROBE_OUT") is { Length: > 0 } path)
            File.WriteAllLines(path,
            [
                .. adapters.Select(a => $"adapter {a.Index} '{a.Name}' / {a.Description} kind={a.Kind} virtual={a.IsVirtual} gateway={a.HasGateway} up={a.IsUp} road={a.IsRoad}"),
                .. networks.Select(n => $"network '{n.Name}' {n.Category} adapters={string.Join(',', n.AdapterIds)}"),
                .. links.Select(l => $"link pending={l.Link.IsPending} fingerprint={(l.Link.Fingerprint is null ? "none" : "yes")} public={l.IsPublic}"),
                $"vpn={VpnActive(adapters)} firewall profiles={string.Join(',', firewall.Profiles)} enabled={firewall.Enabled} blockAll={firewall.BlocksAllInbound} blockRule={firewall.BlockRuleForProgram} allowRule={firewall.AllowRuleForProgram}",
            ]);
        // a link exists only for a road: the virtual adapters of this PC add none
        Assert.True(links.Count <= adapters.Count(a => a.IsRoad));
        Assert.All(networks, n => Assert.False(string.IsNullOrEmpty(n.Name)));
        // the test host is no program a rule names
        Assert.NotEqual(true, firewall.BlockRuleForProgram);
    }

    [Fact]
    public void ANetworkChangeIsToldOncePerBurst()
    {
        var count = 0;
        using var watcher = new SuperDropNetworkWatcher(() => Interlocked.Increment(ref count), TimeSpan.FromMilliseconds(100));
        for (var i = 0; i < 20; i++) watcher.Arm();
        Thread.Sleep(600);
        Assert.Equal(1, count);
    }
}
