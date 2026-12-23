using System.Net;
using System.Net.Sockets;
using System.Threading.Channels;
using Org.BouncyCastle.Tls;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

public sealed class SuperDropTlsListenerOptions
{
    /// <summary>true = 127.0.0.1 only (tests, e2e: Windows Firewall would ask the person about anything wider). The real app passes false.</summary>
    public required bool LoopbackOnly { get; init; }
    /// <summary>A port to try first (§19.3: 45871); when it is taken any port is used. null = any port.</summary>
    public int? PreferredPort { get; init; }
    /// <summary>At most this many open lines at once (and handshakes under way); another connection is closed at once.</summary>
    public int MaxConcurrent { get; init; } = 8;
    public TimeSpan HandshakeTimeout { get; init; } = SuperDropTlsOptions.DefaultHandshakeTimeout;
}

/// <summary>A connection the listener turned away, for the test state (<c>tls.refused[{reason}]</c>).</summary>
public sealed record SuperDropTlsRefusal(DateTimeOffset At, SuperDropTlsFailure Failure, string Reason, IPEndPoint? Remote);

/// <summary>
/// Takes connections, runs the TLS 1.3 handshake on each (10 s at most, ALPN and a client certificate required) and hands over the lines that passed
/// §8.3's check, each with the sender's ID taken from its key. Everything else is closed and written to <see cref="Refused"/>.
/// </summary>
public sealed class SuperDropTlsListener : IAsyncDisposable
{
    private readonly SuperDropIdentity _me;
    private readonly SuperDropTlsListenerOptions _options;
    private readonly Socket _listener;
    private readonly Channel<SuperDropTlsLine> _accepted = Channel.CreateUnbounded<SuperDropTlsLine>();
    private readonly CancellationTokenSource _stop = new();
    private readonly List<SuperDropTlsRefusal> _refused = [];
    private readonly object _lock = new();
    private int _open;
    private int _handshakes;
    private Task? _loop;

    public SuperDropTlsListener(SuperDropIdentity me, SuperDropTlsListenerOptions options)
    {
        _me = me;
        _options = options;
        var loopback = options.LoopbackOnly;
        var address = loopback ? IPAddress.Loopback : IPAddress.IPv6Any;
        _listener = new Socket(address.AddressFamily, SocketType.Stream, ProtocolType.Tcp);
        if (!loopback) _listener.DualMode = true;
        var bound = false;
        if (options.PreferredPort is { } preferred)
        {
            try { _listener.Bind(new IPEndPoint(address, preferred)); bound = true; } catch (SocketException) { }
        }
        if (!bound) _listener.Bind(new IPEndPoint(address, 0));
        Port = ((IPEndPoint)_listener.LocalEndPoint!).Port;
    }

    public int Port { get; }
    public bool IsDefaultPort => _options.PreferredPort is { } p && p == Port;
    /// <summary>The lines that came up, in order. Complete when the listener is disposed.</summary>
    public ChannelReader<SuperDropTlsLine> Accepted => _accepted.Reader;
    public int Handshakes => Volatile.Read(ref _handshakes);
    public int OpenLines => Volatile.Read(ref _open);
    public IReadOnlyList<SuperDropTlsRefusal> Refused { get { lock (_lock) return [.. _refused]; } }
    public event Action<SuperDropTlsRefusal>? RefusedOne;

    public void Start()
    {
        if (_loop is not null) return;
        _listener.Listen(32);
        _loop = Task.Run(AcceptLoop);
    }

    private async Task AcceptLoop()
    {
        while (!_stop.IsCancellationRequested)
        {
            Socket socket;
            try { socket = await _listener.AcceptAsync(_stop.Token).ConfigureAwait(false); }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException or SocketException) { if (_stop.IsCancellationRequested) return; continue; }
            if (Interlocked.Increment(ref _open) > _options.MaxConcurrent)
            {
                Interlocked.Decrement(ref _open);
                Refuse(SuperDropTlsFailure.Busy, "Too many lines at once.", socket.RemoteEndPoint as IPEndPoint);
                socket.Close();
                continue;
            }
            _ = Task.Run(() => Handshake(socket));
        }
    }

    private async Task Handshake(Socket socket)
    {
        var released = false;
        void Release() { if (!released) { released = true; Interlocked.Decrement(ref _open); } }
        var remote = socket.RemoteEndPoint as IPEndPoint;
        var server = new SuperDropTlsServer(SuperDropTlsParts.NewCrypto(), _me);
        try
        {
            socket.NoDelay = true;
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(_stop.Token);
            timeout.CancelAfter(_options.HandshakeTimeout);
            var protocol = new TlsServerProtocol();
            protocol.Accept(server);
            await SuperDropTlsHandshake.RunAsync(socket, protocol, timeout.Token).ConfigureAwait(false);
            var key = server.PeerCertificate is { } der ? SuperDropPeerCheck.PublicKeyOf(der) : null;
            var id = key is null ? null : SuperDropId.FromPublicKey(key);
            if (key is null || id is null) throw new SuperDropTlsException(SuperDropTlsFailure.NoCertificate, "The client showed no usable certificate.");
            Interlocked.Increment(ref _handshakes);
            var line = new SuperDropTlsLine(socket, protocol, id, key, isServer: true, Release);
            if (!_accepted.Writer.TryWrite(line)) line.Abort();
        }
        catch (Exception e)
        {
            socket.Close();
            Release();
            var explained = SuperDropTlsHandshake.Explain(e, null, _stop.Token);
            if (_stop.IsCancellationRequested) return;
            Refuse(explained is SuperDropTlsException t ? t.Failure : SuperDropTlsFailure.Protocol, explained.Message, remote);
        }
    }

    private void Refuse(SuperDropTlsFailure failure, string reason, IPEndPoint? remote)
    {
        var refusal = new SuperDropTlsRefusal(DateTimeOffset.UtcNow, failure, reason, remote);
        lock (_lock) { _refused.Add(refusal); if (_refused.Count > 200) _refused.RemoveAt(0); }
        RefusedOne?.Invoke(refusal);
    }

    public async ValueTask DisposeAsync()
    {
        _stop.Cancel();
        _listener.Close();
        _accepted.Writer.TryComplete();
        if (_loop is not null) { try { await _loop.ConfigureAwait(false); } catch (Exception e) when (e is OperationCanceledException or SocketException or ObjectDisposedException) { } }
        while (_accepted.Reader.TryRead(out var line)) line.Abort();
    }
}
