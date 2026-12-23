using System.Net;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>What a signal line (§20.4) asks of the program that owns the radio. Called on any thread; the owner marshals.</summary>
public interface ISuperDropSignalHost
{
    /// <summary>May this computer take a signal line from <paramref name="peer"/> now (blocked, not allowed to see this PC, too many at once, too soon again)?</summary>
    SuperDropSignalAdmission Admit(SuperDropId peer);
    /// <summary>The Bluetooth members of this computer's hello for <paramref name="peer"/>: the key only to a computer this one trusts, the tokens only to one that may see it. Null = none.</summary>
    SuperDropHelloSignal? HelloFor(SuperDropId peer);
    /// <summary>The other computer's hello told something.</summary>
    void PeerSignal(SuperDropId peer, SuperDropHelloSignal signal);
    /// <summary>The key the TLS handshake proved for <paramref name="peer"/> (§14.12: a trusted computer's public key is kept from any authenticated line, for NB16).</summary>
    void PeerKey(SuperDropId peer, byte[] key) { }
    /// <summary>A <c>near</c> arrived on a line this computer answered: take it and return this computer's own (null = none, the other is not trusted).</summary>
    SuperDropMessage.Near? NearAnswer(SuperDropId peer, SuperDropMessage.Near received);
}

public enum SuperDropSignalAdmission { Show, Busy }

public enum SuperDropSignalOutcome { Done, Busy, Failed }

/// <summary>
/// §20.4: a short line that carries only Bluetooth members and one <c>near</c> each way. Never a question, never counted for the limits of §14.8; it ends in 5 seconds.
/// The first frame of a line whose hello says <c>sig:1</c> is taken here instead of by a receiving session.
/// </summary>
public static class SuperDropSignalLines
{
    public static readonly TimeSpan Seconds = TimeSpan.FromSeconds(5);

    /// <summary>Looks at the first frame: when it is a hello with <c>sig:1</c> the line is served and true comes back; otherwise the frame is handed back to the line.</summary>
    public static async Task<bool> TryServeAsync(SuperDropTlsLine line, ISuperDropSignalHost host, string name, string os, TimeSpan helloWait, CancellationToken cancel)
    {
        SuperDropRawFrame frame;
        try
        {
            // a signal line speaks first at once; a line that is silent is an ordinary one that waits to hear this computer's hello (connect by address sends nothing: §19.4)
            if (await line.TryReadFrameAsync(TimeSpan.FromMilliseconds(Math.Min(helloWait.TotalMilliseconds, 600)), cancel).ConfigureAwait(false) is not { } first) return false;
            frame = first;
        }
        catch (Exception e) when (e is OperationCanceledException or SuperDropFrameException || SuperDropWire.IsLineError(e) || e is EndOfStreamException)
        {
            line.Abort();
            return true;
        }
        SuperDropMessage.Hello? hello = null;
        if (frame.Type == SuperDropRawFrame.Control && SuperDropMessages.Decode(frame.Payload).Message is SuperDropMessage.Hello h && h.Signal.SignalLine) hello = h;
        if (hello is null) { line.PushBack(frame); return false; }

        try
        {
            if (host.Admit(line.PeerId) != SuperDropSignalAdmission.Show)
            {
                await SuperDropWire.SendAsync(line, new SuperDropMessage.Error("busy"), cancel).ConfigureAwait(false);
                await line.CloseAsync().ConfigureAwait(false);
                return true;
            }
            var mine = new SuperDropMessage.Hello([SuperDropHello.ProtocolVersion], name, os) { Signal = host.HelloFor(line.PeerId) ?? new SuperDropHelloSignal() };
            await SuperDropWire.SendAsync(line, mine, cancel).ConfigureAwait(false);
            host.PeerSignal(line.PeerId, hello.Signal);
            host.PeerKey(line.PeerId, line.PeerPublicKey);
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            limit.CancelAfter(Seconds);
            while (true)
            {
                var item = await SuperDropWire.ReadAsync(line, limit.Token).ConfigureAwait(false);
                if (item.Kind != WireKind.Message) break;
                if (item.Message is SuperDropMessage.Ping) continue;
                if (item.Message is SuperDropMessage.Near near && host.NearAnswer(line.PeerId, near) is { } answer)
                    await SuperDropWire.SendAsync(line, answer, limit.Token).ConfigureAwait(false);
                break;
            }
            await line.CloseAsync().ConfigureAwait(false);
        }
        catch (Exception e) when (e is OperationCanceledException || SuperDropWire.IsLineError(e)) { line.Abort(); }
        return true;
    }

    /// <summary>Opens a signal line to <paramref name="peer"/> and runs it to its end. <paramref name="near"/> is sent once the other's hello is in (null = none: the line ends then).</summary>
    public static async Task<SuperDropSignalOutcome> PullAsync(
        SuperDropIdentity me, SuperDropEndpoint endpoint, SuperDropId peer, string name, string os, SuperDropHelloSignal signal, SuperDropMessage.Near? near,
        Action<SuperDropHelloSignal> onPeerSignal, Action<SuperDropMessage.Near> onNear, CancellationToken cancel, Action<byte[]>? onPeerKey = null)
    {
        SuperDropTlsLine? line = null;
        try
        {
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            limit.CancelAfter(Seconds);
            line = await SuperDropTlsConnector.ConnectAsync(me, new IPEndPoint(endpoint.Address, endpoint.Port), peer, null, limit.Token).ConfigureAwait(false);
            var hello = new SuperDropMessage.Hello([SuperDropHello.ProtocolVersion], name, os) { Signal = signal with { SignalLine = true } };
            await SuperDropWire.SendAsync(line, hello, limit.Token).ConfigureAwait(false);
            var heard = false;
            while (true)
            {
                var item = await SuperDropWire.ReadAsync(line, limit.Token).ConfigureAwait(false);
                if (item.Kind != WireKind.Message) return heard ? SuperDropSignalOutcome.Done : SuperDropSignalOutcome.Failed;
                switch (item.Message)
                {
                    case SuperDropMessage.Ping: continue;
                    case SuperDropMessage.Hello reply:
                        heard = true;
                        onPeerSignal(reply.Signal);
                        onPeerKey?.Invoke(line.PeerPublicKey);
                        if (near is null) { await line.CloseAsync().ConfigureAwait(false); return SuperDropSignalOutcome.Done; }
                        await SuperDropWire.SendAsync(line, near, limit.Token).ConfigureAwait(false);
                        continue;
                    case SuperDropMessage.Near theirs when heard:
                        onNear(theirs);
                        await line.CloseAsync().ConfigureAwait(false);
                        return SuperDropSignalOutcome.Done;
                    case SuperDropMessage.Error { Code: "busy" }:
                        line.Abort();
                        return SuperDropSignalOutcome.Busy;
                    default:
                        line.Abort();
                        return SuperDropSignalOutcome.Failed;
                }
            }
        }
        catch (Exception e) when (e is OperationCanceledException || SuperDropWire.IsLineError(e) || e is SuperDropTlsException)
        {
            return SuperDropSignalOutcome.Failed;
        }
        finally { line?.Abort(); }
    }
}
