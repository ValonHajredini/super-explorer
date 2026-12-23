using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Threading.Channels;
using Org.BouncyCastle.Security;
using Org.BouncyCastle.Tls;
using Org.BouncyCastle.Tls.Crypto;
using Org.BouncyCastle.Tls.Crypto.Impl.BC;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>Why a secure line did not come up (or went down). Words for the person are the sessions lane's; this is the machine's reason.</summary>
public enum SuperDropTlsFailure
{
    /// <summary>The TCP connection could not be made or broke.</summary>
    Network,
    /// <summary>The handshake took longer than 10 seconds (§9.2 rule 3 and the line's own limit).</summary>
    Timeout,
    Cancelled,
    /// <summary>The other side broke TLS 1.3 (an older version, no ALPN, garbage).</summary>
    Protocol,
    /// <summary>The other side showed no usable certificate (§8.2).</summary>
    NoCertificate,
    /// <summary>A good key, but not the computer that was picked (§8.3).</summary>
    WrongComputer,
    /// <summary>The line ended without the other side saying so (a cut cable, a killed process).</summary>
    EndedWithoutNotice,
    /// <summary>Too many lines at once on the listener.</summary>
    Busy,
}

public sealed class SuperDropTlsException(SuperDropTlsFailure failure, string message, Exception? inner = null) : IOException(message, inner)
{
    public SuperDropTlsFailure Failure { get; } = failure;
}

/// <summary>A frame that breaks §9.1: the reader closes the connection and answers nothing.</summary>
public sealed class SuperDropFrameException(string message) : IOException(message);

/// <summary>One frame of §9.1 before the message is read from it: the type byte (1 control, 2 data) and the payload.</summary>
public readonly record struct SuperDropRawFrame(byte Type, byte[] Payload)
{
    public const byte Control = 1, Data = 2;
}

public sealed class SuperDropTlsOptions
{
    public static readonly TimeSpan DefaultHandshakeTimeout = TimeSpan.FromSeconds(10);
    public TimeSpan HandshakeTimeout { get; init; } = DefaultHandshakeTimeout;
}

/// <summary>
/// An open private line (rule book §8): TLS 1.3 only, ALPN <c>superdrop/1</c>, both sides showed a certificate, and <see cref="PeerId"/> is the ID of the computer
/// on the other end, taken from the key it proved it holds. Driven by BouncyCastle's non-blocking engine, so reads and writes run at the same time from two
/// tasks (full duplex): the engine is touched only under a lock that is held for the length of a memory operation, never for I/O.
/// <para>One reader and one writer at a time on the raw methods; <see cref="WriteFrameAsync"/> / <see cref="WriteDataFrameAsync"/> are safe from many tasks (a frame is never interleaved).
/// Cancelling a read that is waiting is safe; cancelling a write that has begun ends the line (a half-sent record cannot be taken back).</para>
/// </summary>
public sealed class SuperDropTlsLine : IAsyncDisposable, IDisposable
{
    public const int MaxControlPayload = 64 * 1024;
    public const int MaxDataPayload = 8 + 8 * 1024 * 1024;
    /// <summary>What this app writes in one data frame: small enough that a ping, written between frames, is never far behind (the Mac sends 8 MiB and a reader takes them).</summary>
    public const int MaxSendDataBytes = 1024 * 1024;

    private readonly Socket _socket;
    private readonly NetworkStream _network;
    private readonly TlsProtocol _protocol;
    private readonly object _gate = new();
    private readonly SemaphoreSlim _send = new(1, 1);
    private readonly SemaphoreSlim _read = new(1, 1);
    private readonly SemaphoreSlim _frameWrite = new(1, 1);
    private readonly byte[] _receive = new byte[128 * 1024];
    private byte[] _outgoing = new byte[160 * 1024];
    private readonly Action? _onDisposed;
    private int _disposed;
    private bool _peerClosed;
    private long _bytesRead, _bytesWritten;
    private long _lastReceivedTicks = Environment.TickCount64;

    internal SuperDropTlsLine(Socket socket, TlsProtocol protocol, SuperDropId peerId, byte[] peerPublicKey, bool isServer, Action? onDisposed)
    {
        _socket = socket;
        _network = new NetworkStream(socket, ownsSocket: false);
        _protocol = protocol;
        PeerId = peerId;
        PeerPublicKey = peerPublicKey;
        IsServer = isServer;
        _onDisposed = onDisposed;
        Remote = socket.RemoteEndPoint as IPEndPoint;
        Local = socket.LocalEndPoint as IPEndPoint;
    }

    /// <summary>The computer on the other end: from its certificate's key, never from anything it said.</summary>
    public SuperDropId PeerId { get; }
    public byte[] PeerPublicKey { get; }
    public bool IsServer { get; }
    public IPEndPoint? Remote { get; }
    public IPEndPoint? Local { get; }
    /// <summary>Plaintext bytes delivered to the reader / accepted from the writer.</summary>
    public long BytesRead => Interlocked.Read(ref _bytesRead);
    public long BytesWritten => Interlocked.Read(ref _bytesWritten);
    /// <summary>When any byte last arrived from the other side (ciphertext, so a long frame in progress counts). The 15 seconds of silence of §13.2 are counted from here, never from whole frames.</summary>
    public TimeSpan SilentFor => TimeSpan.FromMilliseconds(Math.Max(0, Environment.TickCount64 - Interlocked.Read(ref _lastReceivedTicks)));
    public bool IsClosed => Volatile.Read(ref _disposed) != 0;

    // ---- raw bytes ------------------------------------------------------------------------------------------------------

    /// <summary>Reads at least one byte, or 0 when the other side closed the line (and said so). A line cut without notice throws.</summary>
    public async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellation = default)
    {
        if (buffer.IsEmpty) return 0;
        await _read.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            while (true)
            {
                cancellation.ThrowIfCancellationRequested();
                ThrowIfDisposed();
                var wanted = Math.Min(buffer.Length, 256 * 1024);
                var temporary = System.Buffers.ArrayPool<byte>.Shared.Rent(wanted);
                try
                {
                    int n;
                    bool closed;
                    lock (_gate)
                    {
                        n = _protocol.ReadInput(temporary, 0, wanted);
                        closed = _protocol.IsClosed;
                    }
                    if (n > 0)
                    {
                        temporary.AsSpan(0, n).CopyTo(buffer.Span);
                        Interlocked.Add(ref _bytesRead, n);
                        return n;
                    }
                    if (closed || _peerClosed) { _peerClosed = true; return 0; }
                }
                finally { System.Buffers.ArrayPool<byte>.Shared.Return(temporary); }

                int received;
                try { received = await _network.ReadAsync(_receive, cancellation).ConfigureAwait(false); }
                catch (OperationCanceledException) { throw; }
                catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException)
                {
                    Abort();
                    throw new SuperDropTlsException(SuperDropTlsFailure.Network, "The line broke.", e);
                }
                if (received == 0)
                {
                    Abort();
                    throw new SuperDropTlsException(SuperDropTlsFailure.EndedWithoutNotice, "The line ended without the other side closing it.");
                }
                Interlocked.Exchange(ref _lastReceivedTicks, Environment.TickCount64);
                try { lock (_gate) _protocol.OfferInput(_receive, 0, received); }
                catch (Exception e) when (e is TlsException or IOException)
                {
                    await TryFlushAsync().ConfigureAwait(false); // the alert it raised, so the other side hears why
                    Abort();
                    throw new SuperDropTlsException(SuperDropTlsFailure.Protocol, "The other side broke the secure line.", e);
                }
                await FlushAsync(cancellation, mayWait: false).ConfigureAwait(false); // what the engine answered (an alert, a key update)
            }
        }
        finally { _read.Release(); }
    }

    /// <summary>Reads exactly <paramref name="buffer"/>.Length bytes; <see cref="EndOfStreamException"/> when the line closes first.</summary>
    public async ValueTask ReadExactlyAsync(Memory<byte> buffer, CancellationToken cancellation = default)
    {
        while (!buffer.IsEmpty)
        {
            var n = await ReadAsync(buffer, cancellation).ConfigureAwait(false);
            if (n == 0) throw new EndOfStreamException("The other side closed the line.");
            buffer = buffer[n..];
        }
    }

    /// <summary>Writes every byte (encrypted, in order). Safe from one task at a time; see the class remarks.</summary>
    public async ValueTask WriteAsync(ReadOnlyMemory<byte> data, CancellationToken cancellation = default)
    {
        while (!data.IsEmpty)
        {
            cancellation.ThrowIfCancellationRequested();
            ThrowIfDisposed();
            var take = Math.Min(data.Length, 128 * 1024);
            lock (_gate)
            {
                if (_protocol.IsClosed) throw new SuperDropTlsException(SuperDropTlsFailure.Network, "The line is closed.");
                var piece = data.Span[..take];
                _protocol.WriteApplicationData(piece);
            }
            Interlocked.Add(ref _bytesWritten, take);
            data = data[take..];
            await FlushAsync(cancellation).ConfigureAwait(false);
        }
    }

    // ---- frames (§9.1): the wire lane owns the messages, this is only the 4-byte length / 1-byte type / payload --------------

    /// <summary>One control frame (type 1). The payload is at most 64 KiB.</summary>
    public ValueTask WriteFrameAsync(byte type, ReadOnlyMemory<byte> payload, CancellationToken cancellation = default)
    {
        var limit = type == SuperDropRawFrame.Control ? MaxControlPayload : type == SuperDropRawFrame.Data ? MaxSendDataBytes + 8 : -1;
        if (limit < 0 || payload.Length > limit) throw new ArgumentOutOfRangeException(nameof(payload), "A frame over its limit is never sent.");
        return WriteFrameCoreAsync(type, ReadOnlyMemory<byte>.Empty, payload, cancellation);
    }

    /// <summary>Already-framed bytes (one or several whole frames, as <c>SuperDropFrame.Encode</c> makes them) written as one piece: no other frame can come in between (§15.7: a small file goes out in one write).</summary>
    public async ValueTask WriteFramesAsync(ReadOnlyMemory<byte> frames, CancellationToken cancellation = default)
    {
        await _frameWrite.WaitAsync(cancellation).ConfigureAwait(false);
        try { await WriteAsync(frames, cancellation).ConfigureAwait(false); }
        finally { _frameWrite.Release(); }
    }

    /// <summary>A data frame (type 2): the 8-byte big-endian offset in the file, then the bytes (at most 8 MiB of them).</summary>
    public ValueTask WriteDataFrameAsync(long offset, ReadOnlyMemory<byte> bytes, CancellationToken cancellation = default)
    {
        if (bytes.Length > MaxSendDataBytes) throw new ArgumentOutOfRangeException(nameof(bytes), "At most 1 MiB of file bytes go in one frame (a reader accepts 8 MiB).");
        var head = new byte[8];
        BinaryPrimitives.WriteInt64BigEndian(head, offset);
        return WriteFrameCoreAsync(SuperDropRawFrame.Data, head, bytes, cancellation);
    }

    private async ValueTask WriteFrameCoreAsync(byte type, ReadOnlyMemory<byte> head, ReadOnlyMemory<byte> body, CancellationToken cancellation)
    {
        await _frameWrite.WaitAsync(cancellation).ConfigureAwait(false);
        try
        {
            var header = new byte[5 + head.Length];
            BinaryPrimitives.WriteUInt32BigEndian(header, (uint)(1 + head.Length + body.Length));
            header[4] = type;
            head.Span.CopyTo(header.AsSpan(5));
            await WriteAsync(header, cancellation).ConfigureAwait(false);
            if (!body.IsEmpty) await WriteAsync(body, cancellation).ConfigureAwait(false);
        }
        finally { _frameWrite.Release(); }
    }

    /// <summary>
    /// The next frame. A frame longer than its limit, with a type other than 1 or 2, or with no type byte, is a <see cref="SuperDropFrameException"/>: the caller
    /// closes the line and answers nothing (§9.1). The length is checked before a byte of the payload is read or allocated.
    /// </summary>
    public async ValueTask<SuperDropRawFrame> ReadFrameAsync(CancellationToken cancellation = default)
    {
        if (_pushedBack is { } again) { _pushedBack = null; return again; }
        if (_begunFrame is { } begun)
        {
            var whole = await begun.WaitAsync(cancellation).ConfigureAwait(false); // given up by this caller: the next one still gets the frame
            _begunFrame = null;
            return whole;
        }
        var header = new byte[5];
        await ReadExactlyAsync(header.AsMemory(0, 4), cancellation).ConfigureAwait(false);
        var length = BinaryPrimitives.ReadUInt32BigEndian(header);
        if (length < 1) throw new SuperDropFrameException("A frame has at least a type byte.");
        if (length > 1 + (uint)MaxDataPayload) throw new SuperDropFrameException("A frame over the largest limit.");
        await ReadExactlyAsync(header.AsMemory(4, 1), cancellation).ConfigureAwait(false);
        var type = header[4];
        var payloadLength = (int)length - 1;
        if (type == SuperDropRawFrame.Control ? payloadLength > MaxControlPayload : type == SuperDropRawFrame.Data ? payloadLength < 8 || payloadLength > MaxDataPayload : true)
            throw new SuperDropFrameException("A frame that breaks §9.1.");
        var payload = new byte[payloadLength];
        await ReadExactlyAsync(payload, cancellation).ConfigureAwait(false);
        return new SuperDropRawFrame(type, payload);
    }

    private SuperDropRawFrame? _pushedBack;
    private Task<SuperDropRawFrame>? _begunFrame;

    /// <summary>
    /// Waits up to <paramref name="wait"/> for the next frame; null = none came whole in that time. The read is NOT cancelled then: it goes on, and the next <see cref="ReadFrameAsync"/>
    /// gets its frame. (Cancelling it could throw away the first bytes of a frame that was just arriving, and everything after them would be read out of step.)
    /// </summary>
    public async ValueTask<SuperDropRawFrame?> TryReadFrameAsync(TimeSpan wait, CancellationToken cancellation = default)
    {
        var read = _begunFrame ?? ReadFrameAsync(CancellationToken.None).AsTask();
        _begunFrame = null;
        if (await Task.WhenAny(read, Task.Delay(wait, cancellation)).ConfigureAwait(false) == read) return await read.ConfigureAwait(false);
        _begunFrame = read;
        _ = read.ContinueWith(static t => t.Exception, CancellationToken.None, TaskContinuationOptions.OnlyOnFaulted, TaskScheduler.Default); // a line that ends unread is no unobserved error
        cancellation.ThrowIfCancellationRequested();
        return null;
    }

    /// <summary>Gives a frame that was read to look at it back, so the next <see cref="ReadFrameAsync"/> returns it first (the line's first frame decides who answers it).</summary>
    public void PushBack(SuperDropRawFrame frame) => _pushedBack = frame;

    // ---- closing --------------------------------------------------------------------------------------------------------

    /// <summary>
    /// Says close_notify, flushes it, half-closes the socket, then reads and throws away whatever the other side still sends until it ends or 3 seconds pass, and only then
    /// closes. Closing at once with unread bytes in the socket makes Windows answer with a reset, and the other side then loses the last thing we sent (saved, decline, error).
    /// </summary>
    public async ValueTask CloseAsync()
    {
        if (Volatile.Read(ref _disposed) == 0)
        {
            try
            {
                lock (_gate) _protocol.Close();
                using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                await FlushAsync(cancel.Token).ConfigureAwait(false);
                try { _socket.Shutdown(SocketShutdown.Send); } catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
                var sink = new byte[16 * 1024];
                while (await _network.ReadAsync(sink, cancel.Token).ConfigureAwait(false) > 0) { }
            }
            catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException or OperationCanceledException or SuperDropTlsException or TlsException) { }
        }
        Abort();
    }

    /// <summary>Ends the line now, with no notice (a cancelled transfer that must not wait).</summary>
    public void Abort()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        try { _socket.Close(); } catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
        _onDisposed?.Invoke();
    }

    public void Dispose() => Abort();
    /// <summary>Ends the line at once (like <see cref="Abort"/>); the polite end, which waits for the other side, is <see cref="CloseAsync"/>.</summary>
    public ValueTask DisposeAsync() { Abort(); return ValueTask.CompletedTask; }

    private void ThrowIfDisposed()
    {
        if (Volatile.Read(ref _disposed) != 0) throw new SuperDropTlsException(SuperDropTlsFailure.Network, "The line is closed.");
    }

    private async Task TryFlushAsync()
    {
        try { using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(1)); await FlushAsync(cancel.Token).ConfigureAwait(false); }
        catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException or OperationCanceledException or SuperDropTlsException) { }
    }

    /// <summary>
    /// Sends what the engine has produced, in order. Ciphertext is taken from the engine while holding the send lock, so two flushes can never swap two pieces.
    /// The reader passes <paramref name="mayWait"/> = false: it must never wait behind a writer that is blocked on a full socket (both computers writing 8 MiB at once
    /// would then wait for each other for ever); whoever holds the lock looks again after it lets go, so nothing the reader produced is left behind.
    /// </summary>
    internal async ValueTask FlushAsync(CancellationToken cancellation, bool mayWait = true)
    {
        while (true)
        {
            if (mayWait) await _send.WaitAsync(cancellation).ConfigureAwait(false);
            else if (!_send.Wait(0)) return;
            try
            {
                while (true)
                {
                    int n;
                    lock (_gate)
                    {
                        var available = _protocol.GetAvailableOutputBytes();
                        if (available == 0) break;
                        if (available > _outgoing.Length) _outgoing = new byte[Math.Min(available, 1 << 20)];
                        n = _protocol.ReadOutput(_outgoing, 0, _outgoing.Length);
                    }
                    if (n == 0) break;
                    try { await _network.WriteAsync(_outgoing.AsMemory(0, n), cancellation).ConfigureAwait(false); }
                    catch (OperationCanceledException) { Abort(); throw; } // a half-sent record cannot be taken back
                    catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException)
                    {
                        Abort();
                        throw new SuperDropTlsException(SuperDropTlsFailure.Network, "The line broke.", e);
                    }
                }
            }
            finally { _send.Release(); }
            lock (_gate) { if (Volatile.Read(ref _disposed) != 0 || _protocol.GetAvailableOutputBytes() == 0) return; }
        }
    }
}

/// <summary>The shared parts of both ends' TLS configuration (§8.1, §8.2): 1.3 only, ALPN <c>superdrop/1</c>, ECDSA P-256 / SHA-256 certificates.</summary>
internal static class SuperDropTlsParts
{
    public static readonly List<ProtocolName> Alpn = [ProtocolName.AsUtf8Encoding("superdrop/1")];
    public static readonly int[] CipherSuites = [CipherSuite.TLS_AES_128_GCM_SHA256, CipherSuite.TLS_AES_256_GCM_SHA384];
    public static readonly SignatureAndHashAlgorithm Scheme = SignatureScheme.GetSignatureAndHashAlgorithm(SignatureScheme.ecdsa_secp256r1_sha256);

    public static BcTlsCrypto NewCrypto() => new(new SecureRandom());

    public static TlsCredentialedSigner Credentials(TlsContext context, BcTlsCrypto crypto, SuperDropIdentity me, byte[] requestContext)
    {
        var certificate = new Certificate(requestContext, [new CertificateEntry(crypto.CreateCertificate(me.CertificateDer), null)]);
        return new BcDefaultTlsCredentialedSigner(new TlsCryptoParameters(context), crypto, me.BouncyCastlePrivateKey(), certificate, Scheme);
    }

    public static bool UsesOurProtocol(TlsContext context) => context.SecurityParameters.ApplicationProtocol?.GetUtf8Decoding() == "superdrop/1";
}

internal sealed class SuperDropTlsServer(BcTlsCrypto crypto, SuperDropIdentity me) : DefaultTlsServer(crypto)
{
    public byte[]? PeerCertificate { get; private set; }

    protected override ProtocolVersion[] GetSupportedVersions() => ProtocolVersion.TLSv13.Only();
    protected override int[] GetSupportedCipherSuites() => SuperDropTlsParts.CipherSuites;
    protected override IList<ProtocolName> GetProtocolNames() => SuperDropTlsParts.Alpn;
    public override TlsCredentials GetCredentials() => SuperDropTlsParts.Credentials(m_context, crypto, me, TlsUtilities.EmptyBytes);
    /// <summary>No session tickets, no resumption (§8: every line proves its key afresh).</summary>
    public override NewSessionTicket GetNewSessionTicket() => null!;

    public override Org.BouncyCastle.Tls.CertificateRequest GetCertificateRequest() =>
        new(TlsUtilities.EmptyBytes, [SuperDropTlsParts.Scheme], null, null);

    public override void NotifyClientCertificate(Certificate clientCertificate)
    {
        if (clientCertificate.IsEmpty) throw new TlsFatalAlert(AlertDescription.certificate_required);
        var der = clientCertificate.GetCertificateAt(0).GetEncoded();
        if (SuperDropPeerCheck.IdOf(der) is null) throw new TlsFatalAlert(AlertDescription.bad_certificate);
        PeerCertificate = der;
    }

    public override void NotifyHandshakeComplete()
    {
        base.NotifyHandshakeComplete();
        if (!SuperDropTlsParts.UsesOurProtocol(m_context) || PeerCertificate is null) throw new TlsFatalAlert(AlertDescription.no_application_protocol);
    }
}

internal sealed class SuperDropTlsClient : DefaultTlsClient
{
    private readonly BcTlsCrypto _crypto;
    private readonly SuperDropIdentity _me;
    private readonly SuperDropId? _expected;

    public SuperDropTlsClient(BcTlsCrypto crypto, SuperDropIdentity me, SuperDropId? expected) : base(crypto)
    {
        _crypto = crypto;
        _me = me;
        _expected = expected;
    }

    public byte[]? PeerCertificate { get; private set; }
    /// <summary>What the check of §8.3 said, once a certificate was shown.</summary>
    public SuperDropPeerVerdict? Verdict { get; private set; }

    protected override ProtocolVersion[] GetSupportedVersions() => ProtocolVersion.TLSv13.Only();
    protected override int[] GetSupportedCipherSuites() => SuperDropTlsParts.CipherSuites;
    protected override IList<ProtocolName> GetProtocolNames() => SuperDropTlsParts.Alpn;
    public override TlsAuthentication GetAuthentication() => new Authentication(this);

    public override void NotifyHandshakeComplete()
    {
        base.NotifyHandshakeComplete();
        if (!SuperDropTlsParts.UsesOurProtocol(m_context) || PeerCertificate is null) throw new TlsFatalAlert(AlertDescription.no_application_protocol);
    }

    private sealed class Authentication(SuperDropTlsClient owner) : TlsAuthentication
    {
        public void NotifyServerCertificate(TlsServerCertificate serverCertificate)
        {
            // §8.3, before this side shows its own certificate or sends a byte: the key must give exactly the ID that was picked
            var certificate = serverCertificate.Certificate;
            if (certificate.IsEmpty) { owner.Verdict = SuperDropPeerVerdict.Unusable; throw new TlsFatalAlert(AlertDescription.bad_certificate); }
            var der = certificate.GetCertificateAt(0).GetEncoded();
            owner.Verdict = SuperDropPeerCheck.Check(der, owner._expected, out _);
            if (owner.Verdict != SuperDropPeerVerdict.Ok) throw new TlsFatalAlert(AlertDescription.bad_certificate);
            owner.PeerCertificate = der;
        }

        public TlsCredentials GetClientCredentials(Org.BouncyCastle.Tls.CertificateRequest certificateRequest) =>
            SuperDropTlsParts.Credentials(owner.m_context, owner._crypto, owner._me, certificateRequest.GetCertificateRequestContext());
    }
}

/// <summary>Opens a line to a computer: TCP, then the TLS 1.3 handshake, then the one check of §8.3.</summary>
public static class SuperDropTlsConnector
{
    /// <summary>
    /// Connects to <paramref name="remote"/> and returns the open line. With <paramref name="expected"/> the key must give that ID (the line fails with
    /// <see cref="SuperDropTlsFailure.WrongComputer"/> before this side sends its certificate or anything else); with null the ID is taken from the key (a typed address, §19.4).
    /// <paramref name="localAddress"/> pins the road (the interface's address, §15.1). The whole connect and handshake must finish within the options' timeout.
    /// </summary>
    public static async Task<SuperDropTlsLine> ConnectAsync(SuperDropIdentity me, IPEndPoint remote, SuperDropId? expected, SuperDropTlsOptions? options = null,
        CancellationToken cancellation = default, IPAddress? localAddress = null)
    {
        options ??= new SuperDropTlsOptions();
        var socket = new Socket(remote.AddressFamily, SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
        var client = new SuperDropTlsClient(SuperDropTlsParts.NewCrypto(), me, expected);
        try
        {
            if (localAddress is not null) socket.Bind(new IPEndPoint(localAddress, 0));
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
            timeout.CancelAfter(options.HandshakeTimeout);
            await socket.ConnectAsync(remote, timeout.Token).ConfigureAwait(false);
            var protocol = new TlsClientProtocol();
            protocol.Connect(client);
            await SuperDropTlsHandshake.RunAsync(socket, protocol, timeout.Token).ConfigureAwait(false);
            if (client.PeerCertificate is null) throw new SuperDropTlsException(SuperDropTlsFailure.NoCertificate, "The other side showed no certificate.");
            var key = SuperDropPeerCheck.PublicKeyOf(client.PeerCertificate)!;
            return new SuperDropTlsLine(socket, protocol, SuperDropId.FromPublicKey(key)!, key, isServer: false, null);
        }
        catch (Exception e)
        {
            socket.Close();
            throw SuperDropTlsHandshake.Explain(e, client.Verdict, cancellation);
        }
    }
}

internal static class SuperDropTlsHandshake
{
    /// <summary>Drives the non-blocking engine over the socket until the handshake is complete (or has failed). The alert the engine raises is sent before the failure is reported.</summary>
    public static async Task RunAsync(Socket socket, TlsProtocol protocol, CancellationToken cancellation)
    {
        using var network = new NetworkStream(socket, ownsSocket: false);
        var buffer = new byte[64 * 1024];
        while (true)
        {
            await SendAsync(network, protocol, cancellation).ConfigureAwait(false);
            if (!protocol.IsHandshaking) return;
            var n = await network.ReadAsync(buffer, cancellation).ConfigureAwait(false);
            if (n == 0) throw new SuperDropTlsException(SuperDropTlsFailure.Protocol, "The other side closed during the handshake.");
            try { protocol.OfferInput(buffer, 0, n); }
            catch (TlsException)
            {
                try { await SendAsync(network, protocol, cancellation).ConfigureAwait(false); } catch (Exception e) when (e is IOException or SocketException or OperationCanceledException) { }
                throw;
            }
        }
    }

    private static async Task SendAsync(NetworkStream network, TlsProtocol protocol, CancellationToken cancellation)
    {
        while (protocol.GetAvailableOutputBytes() is > 0 and var available)
        {
            var bytes = new byte[available];
            var n = protocol.ReadOutput(bytes, 0, bytes.Length);
            await network.WriteAsync(bytes.AsMemory(0, n), cancellation).ConfigureAwait(false);
        }
    }

    /// <summary>The machine's reason for a failed connect or accept.</summary>
    public static Exception Explain(Exception e, SuperDropPeerVerdict? verdict, CancellationToken caller)
    {
        if (e is SuperDropTlsException) return e;
        if (verdict == SuperDropPeerVerdict.WrongComputer) return new SuperDropTlsException(SuperDropTlsFailure.WrongComputer, "This is not the computer you picked.", e);
        if (verdict == SuperDropPeerVerdict.Unusable) return new SuperDropTlsException(SuperDropTlsFailure.NoCertificate, "The other side showed no usable certificate.", e);
        if (e is OperationCanceledException)
            return caller.IsCancellationRequested ? new SuperDropTlsException(SuperDropTlsFailure.Cancelled, "Cancelled.", e) : new SuperDropTlsException(SuperDropTlsFailure.Timeout, "The secure connection took too long.", e);
        if (e is SocketException or IOException or ObjectDisposedException) return new SuperDropTlsException(SuperDropTlsFailure.Network, "The connection failed.", e);
        if (e is TlsException) return new SuperDropTlsException(SuperDropTlsFailure.Protocol, "The secure connection failed.", e);
        return e;
    }
}
