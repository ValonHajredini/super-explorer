using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// What the app is made of: the ONE place that decides which transport Super Drop uses. Outside tests it is the system's DNS-SD and a real listener; the
/// shared folder (a "network" for several test apps) and a silent transport exist only under <c>SE_E2E=1</c>. A Core-level test pins this, so the real
/// composition cannot quietly turn back into a stand-in.
/// </summary>
public static class SuperDropComposition
{
    /// <summary>§19.3: the port a computer that shows itself listens on first.</summary>
    public const int DefaultPort = SuperDropTypedAddress.DefaultPort;

    /// <summary>The transport of a run: tests may use a folder or nothing; everything else looks at the real network.</summary>
    public static ISuperDropTransport Transport(bool isE2E, string? networkFolder, string? hostName = null)
    {
        if (!isE2E) return new SuperDropDnsSdTransport(hostName);
        return string.IsNullOrEmpty(networkFolder) ? new SuperDropSilentTransport() : new SuperDropDirectoryTransport(networkFolder, TimeSpan.FromMilliseconds(250));
    }

    /// <summary>A listener that only pretends (accepts and closes) is for tests; a real run must have the engine's.</summary>
    public static bool PlaceholderListenerAllowed(bool isE2E) => isE2E;

    /// <summary>The port to try first: 45871 for a computer that shows itself, any port for one that is Nobody (§19.3).</summary>
    public static int? PreferredPort(SuperDropVisibility mode) => mode == SuperDropVisibility.Nobody ? null : DefaultPort;
}

/// <summary>What Windows Firewall means for the first listen (§19.2): whether Windows will ask, whether it will refuse. Pure over <see cref="SuperDropFirewallFacts"/>.</summary>
public sealed record SuperDropWindowsFirewall(bool? Enabled, bool Blocked, bool Allowed)
{
    /// <summary>The sentence "Windows will ask once…" is said before the first listen only when it will happen: the firewall is on (or cannot be told), nothing allows or refuses this program yet.</summary>
    public bool SentenceNeeded => Enabled != false && !Blocked && !Allowed;

    public static SuperDropWindowsFirewall From(SuperDropFirewallFacts facts)
    {
        var on = facts.Enabled != false;
        return new(facts.Enabled, on && (facts.BlockRuleForProgram == true || facts.BlocksAllInbound == true), facts.AllowRuleForProgram == true);
    }
}
