namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// NB14 over the wire lane's pairing (§21.6, §14.3): the share runs <see cref="SuperDropPairingMachine"/> inside its sealed frames, so there is ONE pairing implementation
/// (the unifier drops <c>SharePairingMachine</c> for it, as that file's header says). Only the shapes of the messages differ.
/// </summary>
public sealed class SuperDropSharePairingAdapter : ISuperDropSharePairing
{
    private readonly SuperDropPairingMachine _machine;
    private readonly SuperDropPairingRole _role;

    public SuperDropSharePairingAdapter(bool initiator, SuperDropId me, SuperDropId peer, byte[]? nonce = null)
    {
        _role = initiator ? SuperDropPairingRole.Initiator : SuperDropPairingRole.Responder;
        _machine = new SuperDropPairingMachine(_role, me, peer, nonce ?? SuperDropPairCode.RandomNonce());
    }

    public string? Code => _machine.Code;
    public SharePairingResult? Result => _machine.Result is { } r ? new SharePairingResult((SharePairingResultKind)(int)r.Kind, r.ByMe) : null;

    public IReadOnlyList<SharePairingAction> Start() => Map(_machine.Handle(new SuperDropPairingEvent.Start(false)));
    public IReadOnlyList<SharePairingAction> Press(bool ok) => Map(_machine.Handle(new SuperDropPairingEvent.Press(ok)));
    public IReadOnlyList<SharePairingAction> Timeout() => Map(_machine.Handle(new SuperDropPairingEvent.Timeout()));

    public IReadOnlyList<SharePairingAction> Receive(SharePairMessage message)
    {
        SuperDropMessage wire = message switch
        {
            SharePairMessage.Commit c => new SuperDropMessage.Pair(c.Hex, c.Alone),
            SharePairMessage.Nonce n => new SuperDropMessage.PairNonce(n.Hex),
            SharePairMessage.Open o => new SuperDropMessage.PairOpen(o.Hex),
            SharePairMessage.Match m => new SuperDropMessage.PairMatch(m.Ok),
            _ => throw new InvalidOperationException(),
        };
        return Map(_machine.Handle(new SuperDropPairingEvent.Received(wire)));
    }

    private static IReadOnlyList<SharePairingAction> Map(IReadOnlyList<SuperDropPairingAction> actions)
    {
        var list = new List<SharePairingAction>();
        foreach (var action in actions)
            switch (action)
            {
                case SuperDropPairingAction.Send { Message: var m }:
                    SharePairMessage? shared = m switch
                    {
                        SuperDropMessage.Pair p => new SharePairMessage.Commit(p.Commit, p.Alone),
                        SuperDropMessage.PairNonce n => new SharePairMessage.Nonce(n.Nonce),
                        SuperDropMessage.PairOpen o => new SharePairMessage.Open(o.Nonce),
                        SuperDropMessage.PairMatch x => new SharePairMessage.Match(x.Ok),
                        _ => null,
                    };
                    if (shared is not null) list.Add(new SharePairingAction.Send(shared));
                    break;
                case SuperDropPairingAction.ShowCode code: list.Add(new SharePairingAction.ShowCode(code.Code)); break;
                case SuperDropPairingAction.Finish finish: list.Add(new SharePairingAction.Finish(new SharePairingResult((SharePairingResultKind)(int)finish.Result.Kind, finish.Result.ByMe))); break;
            }
        return list;
    }
}
