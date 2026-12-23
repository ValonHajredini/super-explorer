using System.Net;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// "Trust…" with no file (§14.6): this computer opens a line that only pairs. It says hello, and once the other computer's hello says <c>pair:1</c> it starts the pairing as the
/// initiator with <c>alone</c>; the line lives for the pairing and nothing else.
/// </summary>
internal sealed class SuperDropTrustSession : SuperDropSession
{
    private readonly SuperDropHelloCapabilities _caps;
    private SuperDropMessage.Hello? _peerHello;
    private SuperDropPeerRef _peer;
    private readonly string _pairId = "pair-" + Guid.NewGuid().ToString("N")[..16];
    private readonly TaskCompletionSource<SuperDropPairingInfo?> _started = new(TaskCreationOptions.RunContinuationsAsynchronously);

    private SuperDropTrustSession(SuperDropEngine engine, SuperDropTlsLine line, SuperDropPeerRef peer) : base(engine, line)
    {
        _caps = engine.HelloCaps;
        _peer = peer;
    }

    protected override SuperDropPeerRef CurrentPeer => _peer;
    protected override bool PeerSpeaksPairing => _peerHello?.CanPair == true;
    protected override bool InitiatesWhenAsked => true;
    protected override string PairId => _pairId;

    /// <summary>Connects and starts. The card (<see cref="SuperDropPairingInfo"/>) is returned when the pairing has begun; null with a sentence when it could not.</summary>
    public static async Task<(SuperDropPairingInfo? Info, string? Sentence)> StartAsync(SuperDropEngine engine, SuperDropId id, CancellationToken cancel)
    {
        SuperDropTlsLine? line = null;
        var sentence = SuperDropTrustText.PairingFailed(engine.Options.KnownPeer?.Invoke(id)?.Name ?? SuperDropName.Fallback(id));
        foreach (var endpoint in engine.Options.Endpoints(id))
        {
            try { line = await SuperDropTlsConnector.ConnectAsync(engine.Options.Identity, new IPEndPoint(endpoint.Address, endpoint.Port), id, null, cancel).ConfigureAwait(false); break; }
            catch (Exception e) when (e is IOException or System.Net.Sockets.SocketException or OperationCanceledException or SuperDropTlsException) { }
        }
        if (line is null) return (null, sentence);
        var peer = engine.Options.KnownPeer?.Invoke(id) ?? new SuperDropPeerRef(id, SuperDropName.Fallback(id), "computer");
        var session = new SuperDropTrustSession(engine, line, peer);
        engine.AddSession(session);
        _ = session.RunAsync();
        var info = await session._started.Task.WaitAsync(TimeSpan.FromSeconds(15), cancel).ConfigureAwait(false);
        return (info, info is null ? sentence : null);
    }

    private async Task RunAsync()
    {
        try
        {
            StartReader(Line, 0);
            StartTicker();
            Post(async () => { await TrySendAsync(_caps.Hello(Options.Name(), Options.Os)).ConfigureAwait(false); });
            await LoopAsync().ConfigureAwait(false);
        }
        catch (Exception e) when (e is not OutOfMemoryException) { Engine.Log("trust session: " + e.GetType().Name + " " + e.Message); }
        finally
        {
            _started.TrySetResult(null);
            if (LineBroken || Pair is null || Pair.Result is null) Line.Abort(); else await Line.CloseAsync().ConfigureAwait(false);
            Line.Dispose();
            Engine.SessionOver(this);
        }
    }

    protected override async ValueTask OnWireAsync(int lane, WireItem item)
    {
        if (Over) return;
        switch (item.Kind)
        {
            case WireKind.Closed or WireKind.Broken or WireKind.Malformed:
                LineBroken = true;
                await PairLineEndedAsync().ConfigureAwait(false);
                Over = true;
                return;
            case WireKind.Data:
                await EndAsync().ConfigureAwait(false);
                return;
        }
        var message = item.Message!;
        if (message is SuperDropMessage.Ping) return;
        if (message is SuperDropMessage.Error)
        {
            // the other computer would not take it (busy, blocked, not shown): nothing is trusted, and nothing of why is told (§14.7)
            _started.TrySetResult(null);
            Ended = true; Over = true;
            return;
        }
        if (message is SuperDropMessage.Hello hello)
        {
            if (_peerHello is not null) { await EndAsync().ConfigureAwait(false); return; }
            _peerHello = hello;
            _peer = PeerRef(hello.Name, hello.Os);
            if (!Options.Capabilities.Pair || !hello.CanPair) { _started.TrySetResult(null); Over = true; return; }
            await StartPairingAsync(alone: true, incoming: false).ConfigureAwait(false);
            _started.TrySetResult(PairInfo);
            return;
        }
        if (!await HandlePairMessageAsync(message).ConfigureAwait(false)) await EndAsync().ConfigureAwait(false);
    }

    private async ValueTask EndAsync()
    {
        await TrySendAsync(new SuperDropMessage.Error("protocol")).ConfigureAwait(false);
        await PairLineEndedAsync().ConfigureAwait(false);
        Over = true;
    }

    protected override ValueTask OnPairingEndedAsync(SuperDropPairingResult result)
    {
        Ended = true;
        Over = true;
        return ValueTask.CompletedTask;
    }

    protected override async ValueTask OnTickAsync()
    {
        if (Over) return;
        await PairTickAsync().ConfigureAwait(false);
        if (Over) return;
        if (_peerHello is null && DateTimeOffset.UtcNow - Born > Options.Timings.Hello) { _started.TrySetResult(null); Over = true; return; }
    }

    protected override ValueTask OnUnexpectedAsync(Exception e)
    {
        Engine.Log("trust session: " + e.GetType().Name);
        Over = true;
        return ValueTask.CompletedTask;
    }
}
