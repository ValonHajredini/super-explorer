using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

public sealed partial class SuperDropService
{
    private bool receiveNoticeDismissed;

    /// <summary>
    /// The question "who can see this PC here?" while it is open: a network Windows calls Public (this PC is hidden there until the person says
    /// otherwise), or one that cannot be told apart from another. Null = nothing to ask.
    /// </summary>
    public string? VisibilityQuestion
    {
        get
        {
            if (!started || Identity is null || networks is null) return null;
            if (visibilityState.HiddenByPublicNetwork) return SuperDropMapText.PublicNetworkQuestion;
            if (visibilityState.Mode == SuperDropVisibility.Nobody && !visibilityState.IsPending && unknownChoice is null
                && Links.Any(l => l.Link.Fingerprint is null && !l.Link.IsPending)) return SuperDropMapText.NewNetworkQuestion;
            return null;
        }
    }

    /// <summary>The notices of Super Drop itself, lowest order first (the map shows one at a time).</summary>
    public IReadOnlyList<SuperDropNotice> OwnNotices()
    {
        var list = new List<SuperDropNotice>();
        if (IdentityNeedsRepair && Problem is { } problem)
            list.Add(new SuperDropNotice("superdrop.identity-problem", 1, problem, "\uE783")
            {
                Buttons = [new SuperDropNoticeButton("superdrop.make-new-identity", "Make a new identity", MakeNewIdentity)],
            });
        if (RetryingListen && Problem is { } listenProblem)
            list.Add(new SuperDropNotice("superdrop.listen-problem", 2, listenProblem, "\uE783"));
        if (WaitingForFirewallSentence)
            list.Add(new SuperDropNotice("superdrop.firewall", 5, SuperDropMapText.FirewallSentence, "\uE72E")
            {
                Buttons = [new SuperDropNoticeButton("superdrop.firewall.continue", "Continue", ContinueAfterFirewallSentence)],
            });
        if (Firewall is { Blocked: true } && Listening)
            list.Add(new SuperDropNotice("superdrop.firewall-blocked", 6, SuperDropMapText.FirewallBlockedSentence, "\uE72E"));
        if (VisibilityQuestion is { } question)
            list.Add(new SuperDropNotice("superdrop.network-line", 10, question, "\uE839")
            {
                Buttons =
                [
                    new SuperDropNoticeButton("superdrop.network-line.everyone", SuperDropVisibility.Everyone.ChoiceText(), () => SetVisibility(SuperDropVisibility.Everyone)),
                    new SuperDropNoticeButton("superdrop.network-line.trusted", SuperDropVisibility.Trusted.ChoiceText(), () => SetVisibility(SuperDropVisibility.Trusted)),
                    new SuperDropNoticeButton("superdrop.network-line.nobody", SuperDropVisibility.Nobody.ChoiceText(), () => SetVisibility(SuperDropVisibility.Nobody)),
                ],
            });
        if (ReceiveNotice is { } receive && !receiveNoticeDismissed)
            list.Add(new SuperDropNotice("superdrop.receive-line", 20, receive, "\uE8B7")
            {
                Dismiss = () => { receiveNoticeDismissed = true; Raise(); },
            });
        return list.OrderBy(n => n.Order).ToList();
    }

    /// <summary>The sentence about a chosen folder that cannot be used (told once, §16.6), or null.</summary>
    public string? ReceiveNotice
    {
        get
        {
            var resolution = ReceiveResolution;
            return resolution is { UnusablePath: { } path, UnusableProblem: { } problem }
                ? problem.Sentence(Path.GetFileName(path.TrimEnd('\\', '/')) is { Length: > 0 } name ? name : path) : null;
        }
    }
}
