using System.Net;
using System.Net.Sockets;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// Connect by a typed address (§19.4): an ordinary §8 line, the other computer's key gives its ID, its hello gives name and versions. This computer says nothing of itself
/// on this line (the other side's hello comes unasked), the line is closed at once, and nothing is added anywhere: the caller puts the computer on its map.
/// §14 and §16 are the other computer's to apply: its refusal comes before its hello and reads "didn't take the connection".
/// </summary>
internal static class SuperDropConnector
{
    public static async Task<SuperDropConnectResult> RunAsync(SuperDropEngine engine, string typed, SuperDropId? expecting, CancellationToken cancel)
    {
        var address = SuperDropTypedAddress.Parse(typed);
        if (address is null) return new SuperDropConnectResult(null, SuperDropConnectText.NotAnAddress);
        var text = address.FullText;
        IReadOnlyList<IPAddress> addresses;
        try { addresses = await Resolve(address, cancel).ConfigureAwait(false); }
        catch (Exception e) when (e is SocketException or OperationCanceledException or TimeoutException or FormatException) { return new SuperDropConnectResult(null, SuperDropConnectText.NothingAnswered(text)); }
        if (addresses.Count == 0) return new SuperDropConnectResult(null, SuperDropConnectText.NothingAnswered(text));

        var sentence = SuperDropConnectText.NothingAnswered(text);
        foreach (var ip in addresses)
        {
            var endpoint = new IPEndPoint(ip, address.Port);
            SuperDropTlsLine line;
            try { line = await SuperDropTlsConnector.ConnectAsync(engine.Options.Identity, endpoint, expecting, null, cancel).ConfigureAwait(false); }
            catch (SuperDropTlsException e)
            {
                sentence = e.Failure switch
                {
                    // a refusal, a host that is not there, a network that is not reachable: nothing answered; a line that went while the handshake was on: something answered
                    SuperDropTlsFailure.Network when e.InnerException is SocketException { SocketErrorCode: SocketError.ConnectionRefused or SocketError.TimedOut or SocketError.HostUnreachable or SocketError.NetworkUnreachable or SocketError.HostNotFound or SocketError.HostDown or SocketError.AddressNotAvailable } => SuperDropConnectText.NothingAnswered(text),
                    SuperDropTlsFailure.Network when e.InnerException is not SocketException => SuperDropConnectText.TlsFailed(text),
                    SuperDropTlsFailure.Network => SuperDropConnectText.TlsFailed(text),
                    SuperDropTlsFailure.Timeout => SuperDropConnectText.NotSuperDrop(text),
                    SuperDropTlsFailure.Cancelled => throw new OperationCanceledException(cancel),
                    _ => SuperDropConnectText.TlsFailed(text),
                };
                if (sentence == SuperDropConnectText.NothingAnswered(text) && ip != addresses[^1]) continue;
                return new SuperDropConnectResult(null, sentence);
            }
            catch (Exception e) when (e is IOException or SocketException) { continue; }
            await using (line.ConfigureAwait(false))
            {
                if (engine.Options.Identity.Id == line.PeerId) { line.Abort(); return new SuperDropConnectResult(null, SuperDropConnectText.NotNeeded(engine.Options.Name())); }
                using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
                timeout.CancelAfter(engine.Options.Timings.Hello);
                try
                {
                    while (true)
                    {
                        var item = await SuperDropWire.ReadAsync(line, timeout.Token).ConfigureAwait(false);
                        if (item.Kind != WireKind.Message) { line.Abort(); return new SuperDropConnectResult(null, SuperDropConnectText.NotSuperDrop(text)); }
                        switch (item.Message)
                        {
                            case SuperDropMessage.Ping: continue;
                            case SuperDropMessage.Error:
                                // §14: busy, blocked, hidden, tired of questions: the same words for all of them, and nothing of why
                                line.Abort();
                                return new SuperDropConnectResult(null, SuperDropConnectText.NotTaken(text));
                            case SuperDropMessage.Hello hello:
                                var name = SuperDropWireText.HelloName(hello.Name ?? "");
                                if (name.Length == 0) name = SuperDropName.Fallback(line.PeerId);
                                var os = hello.Os is "mac" or "windows" ? hello.Os : "computer";
                                var peer = new SuperDropPeerRef(line.PeerId, name, os);
                                var verdict = SuperDropCompatibility.Decide(engine.HelloCaps.Versions, hello.Versions);
                                line.Abort();
                                if (!verdict.Works)
                                    return new SuperDropConnectResult(peer, SuperDropConnectText.Incompatible(text), hello, endpoint, new SuperDropIncompatibility(verdict, hello.AppVersion));
                                return new SuperDropConnectResult(peer, null, hello, endpoint);
                            default:
                                line.Abort();
                                return new SuperDropConnectResult(null, SuperDropConnectText.NotSuperDrop(text));
                        }
                    }
                }
                catch (OperationCanceledException) when (!cancel.IsCancellationRequested)
                {
                    line.Abort();
                    return new SuperDropConnectResult(null, SuperDropConnectText.NotSuperDrop(text));
                }
                catch (Exception e) when (SuperDropWire.IsLineError(e))
                {
                    line.Abort();
                    return new SuperDropConnectResult(null, SuperDropConnectText.NotTaken(text));
                }
            }
        }
        return new SuperDropConnectResult(null, sentence);
    }

    private static async Task<IReadOnlyList<IPAddress>> Resolve(SuperDropTypedAddress address, CancellationToken cancel)
    {
        if (address.Kind != SuperDropAddressKind.Name)
            return IPAddress.TryParse(address.Host, out var ip) ? [ip] : [];
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        timeout.CancelAfter(TimeSpan.FromSeconds(5));
        var found = await Dns.GetHostAddressesAsync(address.Host, timeout.Token).ConfigureAwait(false);
        return [.. found.OrderBy(a => a.AddressFamily == AddressFamily.InterNetwork ? 0 : 1)];
    }
}
