using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// The engine of Super Drop, one per process (the app, the tray helper): owns the listener, the incoming and outgoing transfers and the queue per computer.
/// No UI: the app shows <see cref="SuperDropIncoming"/> / <see cref="SuperDropOutgoing"/> objects and calls back with answers.
/// </summary>
public sealed class SuperDropEngine : IAsyncDisposable
{
    public SuperDropEngine(SuperDropEngineOptions options) => throw new NotImplementedException();

    /// <summary>The port the listener is on (known after <see cref="Start"/>).</summary>
    public int Port => throw new NotImplementedException();
    public IReadOnlyList<SuperDropIncoming> Incoming => throw new NotImplementedException();
    public IReadOnlyList<SuperDropOutgoing> Outgoing => throw new NotImplementedException();
    public IReadOnlyList<SuperDropPairingInfo> Pairings => throw new NotImplementedException();

    /// <summary>A transfer was added, changed state to something the lists show differently, or removed.</summary>
    public event Action? ListChanged;
    /// <summary>A question came in (the card or notification is made from it).</summary>
    public event Action<SuperDropIncoming>? QuestionAsked;
    /// <summary>A computer asked to be trusted with no file (§14.6), or a pairing came with a file.</summary>
    public event Action<SuperDropPairingInfo>? PairingAsked;
    /// <summary>The engine learned a name, key or lookalike fact about a computer on an authenticated line (the map updates its book).</summary>
    public event Action<SuperDropPeerRef>? PeerSeen;

    /// <summary>Opens the listener and takes up the transfers that were paused (§13.5). Returns when it is listening.</summary>
    public Task StartAsync(CancellationToken cancel = default) => throw new NotImplementedException();

    /// <summary>Walks the paths and queues a send to the computer; the object is returned at once in state Preparing.</summary>
    public SuperDropOutgoing Send(SuperDropId to, IReadOnlyList<string> paths) => throw new NotImplementedException();

    /// <summary>Cancel any transfer (incoming or outgoing) or a pairing by its id.</summary>
    public void Cancel(string transferId) => throw new NotImplementedException();

    /// <summary>The person's answer to a question. True only for the answer that counted (first wins).</summary>
    public bool Answer(string transferId, SuperDropAnswer answer, SuperDropAnswerRoute route) => throw new NotImplementedException();

    /// <summary>"They match" / "They don't match" on a pairing (with a file or alone).</summary>
    public void PairingPress(string pairingId, bool ok) => throw new NotImplementedException();

    /// <summary>Trust… with no file (§14.6): opens a line that only pairs.</summary>
    public SuperDropPairingInfo StartTrust(SuperDropId id) => throw new NotImplementedException();

    /// <summary>Stop trusting / block: the engine forgets what it held for the computer.</summary>
    public void Forget(SuperDropId id) => throw new NotImplementedException();

    /// <summary>Try again now (a paused transfer), or Remove it (frees the held files).</summary>
    public void TryAgain(string transferId) => throw new NotImplementedException();
    public void Remove(string transferId) => throw new NotImplementedException();

    /// <summary>Connect by a typed address (§19.4): the computer found, or the sentence.</summary>
    public Task<SuperDropConnectResult> ConnectAsync(string typed, CancellationToken cancel = default) => throw new NotImplementedException();

    /// <summary>Quit: every transfer that was accepted becomes a pause on both sides (§13.3) and the lines close. Finished when records are written.</summary>
    public Task PauseAllAsync() => throw new NotImplementedException();

    public ValueTask DisposeAsync() => throw new NotImplementedException();
}
