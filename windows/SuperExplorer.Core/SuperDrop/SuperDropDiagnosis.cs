namespace SuperExplorer.Core.SuperDrop;

/// <summary>A fact the checklist could read, could not read, or read as the other thing (§19.2). "Can't tell" is a state, never an error.</summary>
public enum SuperDropFact { Yes, No, Unknown }

/// <summary>The platform whose checklist is made: Windows has no Local Network permission and has the Public network check.</summary>
public enum SuperDropPlatform { Windows, Mac }

/// <summary>One computer on the map that cannot work with this one (§19.6).</summary>
public sealed record SuperDropIncompatibleComputer(string Name, SuperDropIncompatibility Incompatibility);

/// <summary>Everything the checklist is made from, read by the app (§19.2). The checks themselves are pure: <see cref="SuperDropDiagnosis.Checks"/>.</summary>
public sealed record SuperDropDiagnosisFacts
{
    /// <summary>1. The service has started and its listener is up. No comes with <see cref="NotRunningReason"/> when there is one.</summary>
    public SuperDropFact Running { get; init; } = SuperDropFact.Yes;
    public string? NotRunningReason { get; init; }
    /// <summary>2 (Mac only). The system lets the app use the local network.</summary>
    public SuperDropFact LocalNetworkAllowed { get; init; } = SuperDropFact.Yes;
    /// <summary>3. The firewall blocks connections to this app (Yes = blocks).</summary>
    public SuperDropFact FirewallBlocks { get; init; } = SuperDropFact.No;
    /// <summary>3a (Windows). A rule blocks this program (the person pressed Cancel on Windows' question, which leaves a block rule for the .exe).</summary>
    public SuperDropFact FirewallRuleBlocks { get; init; } = SuperDropFact.No;
    /// <summary>3b (Windows only). The network is set to Public.</summary>
    public SuperDropFact PublicNetwork { get; init; } = SuperDropFact.No;
    /// <summary>4. The computer is on a network.</summary>
    public SuperDropFact OnNetwork { get; init; } = SuperDropFact.Yes;
    /// <summary>5. A VPN takes the computer's traffic.</summary>
    public SuperDropFact VpnOn { get; init; } = SuperDropFact.No;
    /// <summary>6. The mode of this network (§16).</summary>
    public SuperDropVisibility Visibility { get; init; } = SuperDropVisibility.Everyone;
    /// <summary>7. Computers on the map now, whether one was ever seen, how long the app has looked, and which computers on the map every connection to failed.</summary>
    public int ComputersOnMap { get; init; }
    public bool SawComputer { get; init; }
    public double SecondsLooking { get; init; }
    public IReadOnlyList<string> Unreachable { get; init; } = [];
    /// <summary>8. The computers that cannot work with this one.</summary>
    public IReadOnlyList<SuperDropIncompatibleComputer> Incompatible { get; init; } = [];
}

/// <summary>The one button a check may offer (§19.1). The app maps each to what it does; none is built from data.</summary>
public enum SuperDropFix { OpenPrivacySettings, OpenFirewallSettings, OpenNetworkSettings, ChangeVisibility, ConnectByAddress, CheckForUpdates }

public static class SuperDropFixes
{
    public static string Title(this SuperDropFix fix, string computer = "PC") => fix switch
    {
        SuperDropFix.OpenPrivacySettings => "Open Privacy Settings",
        SuperDropFix.OpenFirewallSettings => "Open Firewall Settings",
        SuperDropFix.OpenNetworkSettings => "Open Network Settings",
        SuperDropFix.ChangeVisibility => $"Change Who Can See This {computer}",
        SuperDropFix.ConnectByAddress => "Connect by Address…",
        _ => "Check for Updates",
    };
}

public enum SuperDropCheckStatus { Ok, Problem, Unknown }

public enum SuperDropCheckId { Running, LocalNetwork, Firewall, PublicNetwork, Network, Vpn, Visibility, Found, Versions }

public static class SuperDropCheckIds
{
    /// <summary>The check's name in a sentence that points at it ("Fix “Local Network access” first").</summary>
    public static string Name(this SuperDropCheckId id, string computer = "PC") => id switch
    {
        SuperDropCheckId.Running => "Super Drop is running",
        SuperDropCheckId.LocalNetwork => "Local Network access",
        SuperDropCheckId.Firewall => "The firewall",
        SuperDropCheckId.PublicNetwork => "The network type",
        SuperDropCheckId.Network => "A network",
        SuperDropCheckId.Vpn => "A VPN",
        SuperDropCheckId.Visibility => $"Who can see this {computer}",
        SuperDropCheckId.Found => "Computers on this network",
        _ => "Versions",
    };
}

public sealed record SuperDropCheck(SuperDropCheckId Id, SuperDropCheckStatus Status, string Sentence, IReadOnlyList<string>? DetailLines = null, SuperDropFix? Fix = null)
{
    public IReadOnlyList<string> Details => DetailLines ?? [];
}

/// <summary>The checks, in their order, from the facts (§19.1). Pure. Windows says "PC" where the Mac says "Mac".</summary>
public static class SuperDropDiagnosis
{
    /// <summary>How long the app looks before "no other computer has answered" is a problem (§19.1.1).</summary>
    public const double LookSeconds = 15.0;

    /// <summary>The checks "computers are found" cannot be judged without (§19.1.1).</summary>
    public static readonly IReadOnlySet<SuperDropCheckId> Prerequisites = new HashSet<SuperDropCheckId> { SuperDropCheckId.Running, SuperDropCheckId.LocalNetwork, SuperDropCheckId.Network };

    /// <summary>The ids in the order the checklist shows them.</summary>
    public static IReadOnlyList<SuperDropCheckId> Order(SuperDropPlatform platform = SuperDropPlatform.Windows) => platform == SuperDropPlatform.Windows
        ? [SuperDropCheckId.Running, SuperDropCheckId.Firewall, SuperDropCheckId.PublicNetwork, SuperDropCheckId.Network, SuperDropCheckId.Vpn, SuperDropCheckId.Visibility, SuperDropCheckId.Found, SuperDropCheckId.Versions]
        : [SuperDropCheckId.Running, SuperDropCheckId.LocalNetwork, SuperDropCheckId.Firewall, SuperDropCheckId.Network, SuperDropCheckId.Vpn, SuperDropCheckId.Visibility, SuperDropCheckId.Found, SuperDropCheckId.Versions];

    public static IReadOnlyList<SuperDropCheck> Checks(SuperDropDiagnosisFacts f, SuperDropPlatform platform = SuperDropPlatform.Windows)
    {
        var computer = platform == SuperDropPlatform.Windows ? "PC" : "Mac";
        var earlier = new List<SuperDropCheck>();
        foreach (var id in Order(platform))
        {
            if (id == SuperDropCheckId.Found) { earlier.Add(Found(f, earlier, computer)); continue; }
            earlier.Add(One(id, f, platform, computer));
        }
        return earlier;
    }

    /// <summary>The first check that is a problem (the one the person should look at), or null.</summary>
    public static SuperDropCheck? FirstProblem(IEnumerable<SuperDropCheck> checks) => checks.FirstOrDefault(c => c.Status == SuperDropCheckStatus.Problem);

    private static SuperDropCheck One(SuperDropCheckId id, SuperDropDiagnosisFacts f, SuperDropPlatform platform, string computer) => id switch
    {
        SuperDropCheckId.Running => Running(f, computer),
        SuperDropCheckId.LocalNetwork => LocalNetwork(f, computer),
        SuperDropCheckId.Firewall => Firewall(f, platform),
        SuperDropCheckId.PublicNetwork => PublicNetwork(f, computer),
        SuperDropCheckId.Network => Network(f, computer),
        SuperDropCheckId.Vpn => Vpn(f, computer),
        SuperDropCheckId.Visibility => Visibility(f, computer),
        _ => Versions(f, computer),
    };

    private static SuperDropCheck Running(SuperDropDiagnosisFacts f, string c) => f.Running switch
    {
        SuperDropFact.Yes => new(SuperDropCheckId.Running, SuperDropCheckStatus.Ok, $"Super Drop is running on this {c}."),
        SuperDropFact.No => new(SuperDropCheckId.Running, SuperDropCheckStatus.Problem, $"Super Drop isn’t running on this {c}.", f.NotRunningReason is { } r ? [r] : []),
        _ => new(SuperDropCheckId.Running, SuperDropCheckStatus.Unknown, $"Super Drop is starting on this {c}…"),
    };

    private static SuperDropCheck LocalNetwork(SuperDropDiagnosisFacts f, string c) => f.LocalNetworkAllowed switch
    {
        SuperDropFact.Yes => new(SuperDropCheckId.LocalNetwork, SuperDropCheckStatus.Ok, $"This {c} may use your local network."),
        SuperDropFact.No => new(SuperDropCheckId.LocalNetwork, SuperDropCheckStatus.Problem, "macOS doesn’t allow Super Explorer to find computers on your network.", Fix: SuperDropFix.OpenPrivacySettings),
        _ => new(SuperDropCheckId.LocalNetwork, SuperDropCheckStatus.Unknown, $"Can’t tell whether this {c} may use your local network."),
    };

    private static SuperDropCheck Firewall(SuperDropDiagnosisFacts f, SuperDropPlatform platform) => f.FirewallRuleBlocks == SuperDropFact.Yes
        ? new(SuperDropCheckId.Firewall, SuperDropCheckStatus.Problem, "A Windows Firewall rule blocks Super Drop (the question was answered with Cancel). Remove the block rule or allow Super Drop.", Fix: SuperDropFix.OpenFirewallSettings)
        : f.FirewallBlocks switch
    {
        SuperDropFact.No => new(SuperDropCheckId.Firewall, SuperDropCheckStatus.Ok, "The firewall isn’t blocking Super Explorer."),
        SuperDropFact.Yes => new(SuperDropCheckId.Firewall, SuperDropCheckStatus.Problem,
            platform == SuperDropPlatform.Windows ? "Windows Firewall blocks Super Drop on this network." : "The firewall blocks connections to Super Explorer.",
            Fix: SuperDropFix.OpenFirewallSettings),
        _ => new(SuperDropCheckId.Firewall, SuperDropCheckStatus.Unknown, "Can’t tell what the firewall does."),
    };

    private static SuperDropCheck PublicNetwork(SuperDropDiagnosisFacts f, string c) => f.PublicNetwork switch
    {
        SuperDropFact.No => new(SuperDropCheckId.PublicNetwork, SuperDropCheckStatus.Ok, "This network is not set to Public."),
        SuperDropFact.Yes => new(SuperDropCheckId.PublicNetwork, SuperDropCheckStatus.Problem,
            $"This network is set to Public, which keeps other computers from seeing this {c}.", Fix: SuperDropFix.OpenNetworkSettings),
        _ => new(SuperDropCheckId.PublicNetwork, SuperDropCheckStatus.Unknown, "Can’t tell what kind of network this is."),
    };

    private static SuperDropCheck Network(SuperDropDiagnosisFacts f, string c) => f.OnNetwork switch
    {
        SuperDropFact.Yes => new(SuperDropCheckId.Network, SuperDropCheckStatus.Ok, $"This {c} is on a network."),
        SuperDropFact.No => new(SuperDropCheckId.Network, SuperDropCheckStatus.Problem, $"This {c} isn’t on a network."),
        _ => new(SuperDropCheckId.Network, SuperDropCheckStatus.Unknown, $"Can’t tell whether this {c} is on a network."),
    };

    private static SuperDropCheck Vpn(SuperDropDiagnosisFacts f, string c) => f.VpnOn switch
    {
        SuperDropFact.No => new(SuperDropCheckId.Vpn, SuperDropCheckStatus.Ok, $"No VPN is taking this {c}’s traffic."),
        SuperDropFact.Yes => new(SuperDropCheckId.Vpn, SuperDropCheckStatus.Problem,
            $"A VPN is on and may keep this {c} from seeing computers on your network. Turn it off, or allow local network access in the VPN app."),
        _ => new(SuperDropCheckId.Vpn, SuperDropCheckStatus.Unknown, "Can’t tell whether a VPN is on."),
    };

    private static SuperDropCheck Visibility(SuperDropDiagnosisFacts f, string c) => f.Visibility switch
    {
        SuperDropVisibility.Everyone => new(SuperDropCheckId.Visibility, SuperDropCheckStatus.Ok, $"Other computers can see this {c}."),
        SuperDropVisibility.Nobody => new(SuperDropCheckId.Visibility, SuperDropCheckStatus.Problem, $"This {c} is hidden on this network.", Fix: SuperDropFix.ChangeVisibility),
        _ => new(SuperDropCheckId.Visibility, SuperDropCheckStatus.Problem, $"This {c} only shows itself to computers you trust on this network.", Fix: SuperDropFix.ChangeVisibility),
    };

    private static SuperDropCheck Found(SuperDropDiagnosisFacts f, IReadOnlyList<SuperDropCheck> earlier, string c)
    {
        // §19.1.1: looking needs a running service, the system's leave to use the network and a network. The firewall, a VPN, the network type and who can see
        // this computer are independent facts (each may be the very reason nothing is found) and never hold this check back.
        if (earlier.FirstOrDefault(e => Prerequisites.Contains(e.Id) && e.Status == SuperDropCheckStatus.Problem) is { } blocking)
            return new(SuperDropCheckId.Found, SuperDropCheckStatus.Unknown, $"Not checked yet. Fix “{blocking.Id.Name(c)}” first.");
        const string guestHint = "Guest networks and some office networks keep computers apart — try another network, or connect by address.";
        if (f.Unreachable.Count > 0 && f.Unreachable.Count >= f.ComputersOnMap)
        {
            var lead = f.Unreachable.Count == 1
                ? $"“{f.Unreachable[0]}” is on the map, but this {c} can’t connect to it."
                : $"{f.Unreachable.Count} computers are on the map, but this {c} can’t connect to them.";
            return new(SuperDropCheckId.Found, SuperDropCheckStatus.Problem, lead + " " + guestHint, Fix: SuperDropFix.ConnectByAddress);
        }
        if (f.SawComputer || f.ComputersOnMap > 0) return new(SuperDropCheckId.Found, SuperDropCheckStatus.Ok, "Another computer has been found on this network.");
        if (f.SecondsLooking < LookSeconds) return new(SuperDropCheckId.Found, SuperDropCheckStatus.Unknown, "Still looking for other computers…");
        return new(SuperDropCheckId.Found, SuperDropCheckStatus.Problem, "No other computer has answered on this network. " + guestHint, Fix: SuperDropFix.ConnectByAddress);
    }

    private static SuperDropCheck Versions(SuperDropDiagnosisFacts f, string c)
    {
        if (f.Incompatible.Count == 0) return new(SuperDropCheckId.Versions, SuperDropCheckStatus.Ok, "Every computer found works with this one.");
        var lines = f.Incompatible.Select(i => i.Incompatibility.Reason(i.Name, c)).ToList();
        var needsUpdate = f.Incompatible.Any(i => i.Incompatibility.ThisNeedsUpdate);
        return new(SuperDropCheckId.Versions, SuperDropCheckStatus.Problem, lines[0], lines.Skip(1).ToList(), needsUpdate ? SuperDropFix.CheckForUpdates : null);
    }
}
