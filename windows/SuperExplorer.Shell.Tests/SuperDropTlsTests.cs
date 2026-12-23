using System.Diagnostics;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography;
using Org.BouncyCastle.Security;
using Org.BouncyCastle.Tls;
using Org.BouncyCastle.Tls.Crypto;
using Org.BouncyCastle.Tls.Crypto.Impl.BC;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using Xunit.Abstractions;

namespace SuperExplorer.Shell.Tests;

public class SuperDropTlsTests(ITestOutputHelper output)
{
    private static SuperDropTlsListener Listen(SuperDropIdentity me, int max = 8, TimeSpan? handshake = null)
    {
        var listener = new SuperDropTlsListener(me, new SuperDropTlsListenerOptions { LoopbackOnly = true, MaxConcurrent = max, HandshakeTimeout = handshake ?? TimeSpan.FromSeconds(10) });
        listener.Start();
        return listener;
    }

    private static IPEndPoint At(SuperDropTlsListener l) => new(IPAddress.Loopback, l.Port);
    private static async Task<SuperDropTlsLine> Next(SuperDropTlsListener l) => await l.Accepted.ReadAsync(new CancellationTokenSource(TimeSpan.FromSeconds(10)).Token);

    private static async Task<SuperDropTlsRefusal> Refusal(SuperDropTlsListener l)
    {
        var deadline = DateTime.UtcNow.AddSeconds(10);
        while (DateTime.UtcNow < deadline) { if (l.Refused.Count > 0) return l.Refused[0]; await Task.Delay(20); }
        throw new TimeoutException("no refusal");
    }

    [Fact]
    public async Task BothSidesKnowWhoIsOnTheOtherEndFromTheKeyAndTheBytesFlow()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var sender = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var receiver = await Next(listener);
        Assert.Equal(server.Id, sender.PeerId);
        Assert.Equal(client.Id, receiver.PeerId);
        Assert.True(receiver.IsServer);
        Assert.False(sender.IsServer);
        await sender.WriteAsync("hello"u8.ToArray());
        var buffer = new byte[5];
        await receiver.ReadExactlyAsync(buffer);
        Assert.Equal("hello"u8.ToArray(), buffer);
        Assert.Equal(5, sender.BytesWritten);
        Assert.Equal(5, receiver.BytesRead);
        Assert.Equal(1, listener.Handshakes);
    }

    [Fact]
    public async Task ATypedAddressLearnsTheIdFromTheKey()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var line = await SuperDropTlsConnector.ConnectAsync(client, At(listener), expected: null);
        Assert.Equal(server.Id, line.PeerId);
    }

    [Fact]
    public async Task AnotherComputerThanTheOnePickedFailsBeforeAnythingIsSent()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        using var other = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        var failure = await Assert.ThrowsAsync<SuperDropTlsException>(() => SuperDropTlsConnector.ConnectAsync(client, At(listener), other.Id));
        Assert.Equal(SuperDropTlsFailure.WrongComputer, failure.Failure);
        // the server never got a line, and the client never showed its certificate (the handshake never completed)
        var refusal = await Refusal(listener);
        Assert.Equal(0, listener.Handshakes);
        Assert.False(listener.Accepted.TryRead(out _));
        Assert.NotNull(refusal);
    }

    [Fact]
    public async Task FullDuplexBothSidesReadAndWriteAtTheSameTime()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var a = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var b = await Next(listener);
        const int total = 64 * 1024 * 1024;
        async Task<(long, byte[])> Pump(SuperDropTlsLine line, byte fill)
        {
            var chunk = new byte[256 * 1024];
            Array.Fill(chunk, fill);
            var write = Task.Run(async () => { for (long sent = 0; sent < total; sent += chunk.Length) await line.WriteAsync(chunk); });
            var read = Task.Run(async () =>
            {
                var buf = new byte[256 * 1024];
                long got = 0;
                var seen = new HashSet<byte>();
                while (got < total) { var n = await line.ReadAsync(buf); if (n == 0) break; got += n; for (var i = 0; i < n; i += 4093) seen.Add(buf[i]); seen.Add(buf[n - 1]); }
                return (got, seen.Single());
            });
            await write;
            var (g, s) = await read;
            return (g, [s]);
        }
        var stopwatch = Stopwatch.StartNew();
        var ta = Pump(a, 0xAA);
        var tb = Pump(b, 0xBB);
        var done = await Task.WhenAll(ta, tb).WaitAsync(TimeSpan.FromSeconds(60));
        output.WriteLine($"duplex 2 x {total >> 20} MiB in {stopwatch.Elapsed.TotalSeconds:F2} s");
        Assert.Equal(total, done[0].Item1);
        Assert.Equal(total, done[1].Item1);
        Assert.Equal(0xBB, done[0].Item2[0]); // a reads what b wrote
        Assert.Equal(0xAA, done[1].Item2[0]);
    }

    [Fact]
    public async Task ASpeedOnLoopbackIsMeasured()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var a = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var b = await Next(listener);
        long total = 512L << 20;
        var reader = Task.Run(async () => { var buf = new byte[1 << 20]; long got = 0; while (got < total) { var n = await b.ReadAsync(buf); if (n == 0) break; got += n; } return got; });
        var stopwatch = Stopwatch.StartNew();
        var chunk = new byte[1 << 20];
        for (long sent = 0; sent < total; sent += chunk.Length) await a.WriteAsync(chunk);
        Assert.Equal(total, await reader);
        var rate = total / 1e6 / stopwatch.Elapsed.TotalSeconds;
        output.WriteLine($"SPEED {rate:F0} MB/s ({(Debugger.IsAttached ? "debugger" : "no debugger")}, {(IsOptimized ? "Release" : "Debug")})");
        Assert.True(rate > 20, "far below any sane speed: " + rate);
    }

    private static bool IsOptimized => !typeof(SuperDropTlsLine).Assembly.GetCustomAttributes(typeof(DebuggableAttribute), false).Cast<DebuggableAttribute>().Any(d => d.IsJITOptimizerDisabled);

    [Fact]
    public async Task FramesAreCheckedBeforeTheirBytesAreReadAndEveryLimitHolds()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var a = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var b = await Next(listener);
        await a.WriteFrameAsync(1, "{\"t\":\"x\"}"u8.ToArray());
        var control = await b.ReadFrameAsync();
        Assert.Equal(1, control.Type);
        Assert.Equal("{\"t\":\"x\"}", System.Text.Encoding.UTF8.GetString(control.Payload));
        await a.WriteDataFrameAsync(123456789012L, new byte[] { 1, 2, 3 });
        var data = await b.ReadFrameAsync();
        Assert.Equal(2, data.Type);
        Assert.Equal(11, data.Payload.Length);
        Assert.Equal(123456789012L, System.Buffers.Binary.BinaryPrimitives.ReadInt64BigEndian(data.Payload));
        // writer limits
        await Assert.ThrowsAsync<ArgumentOutOfRangeException>(async () => await a.WriteFrameAsync(1, new byte[64 * 1024 + 1]));
        await Assert.ThrowsAsync<ArgumentOutOfRangeException>(async () => await a.WriteFrameAsync(3, new byte[1]));
        // reader limits: raw bad frames
        foreach (var bad in new[]
        {
            new byte[] { 0, 0, 0, 0 },                                    // no type byte
            new byte[] { 0, 1, 0, 2, 1 },                                  // control over 64 KiB (length 0x10002, type 1)
            new byte[] { 0, 0, 0, 2, 3, 0 },                               // unknown type
            new byte[] { 0, 0, 0, 5, 2, 1, 2, 3, 4 },                      // a data frame with no 8-byte offset
            new byte[] { 0xFF, 0xFF, 0xFF, 0xFF },                         // 4 GiB
            new byte[] { 0, 0x80, 0, 0x0A, 2 },                            // data over 8 MiB + 8
        })
        {
            using var s2 = SuperDropIdentity.Generate();
            await using var x = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
            await using var y = await Next(listener);
            await x.WriteAsync(bad);
            await Assert.ThrowsAsync<SuperDropFrameException>(async () => await y.ReadFrameAsync());
        }
    }

    [Fact]
    public async Task AFrameThatArrivesInTwoHalvesAroundTheLookIsNotLost()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var a = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var b = await Next(listener);
        byte[] first = [0, 0, 0, 6, 1, (byte)'h', (byte)'e', (byte)'l', (byte)'l', (byte)'o'];
        foreach (var cut in new[] { 0, 2, 4, 7 })
        {
            if (cut > 0) await a.WriteAsync(first.AsMemory(0, cut));
            Assert.Null(await b.TryReadFrameAsync(TimeSpan.FromMilliseconds(150)));
            Assert.Null(await b.TryReadFrameAsync(TimeSpan.FromMilliseconds(20))); // looking twice changes nothing
            await a.WriteAsync(first.AsMemory(cut));
            await a.WriteFrameAsync(1, "next"u8.ToArray());
            Assert.Equal("hello", System.Text.Encoding.ASCII.GetString((await b.ReadFrameAsync()).Payload));
            Assert.Equal("next", System.Text.Encoding.ASCII.GetString((await b.TryReadFrameAsync(TimeSpan.FromSeconds(10)))!.Value.Payload));
        }
    }

    [Fact]
    public async Task ManyWritersNeverInterleaveAFrame()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var a = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var b = await Next(listener);
        const int each = 200;
        var writers = Enumerable.Range(0, 8).Select(w => Task.Run(async () =>
        {
            for (var i = 0; i < each; i++) await a.WriteFrameAsync(1, System.Text.Encoding.ASCII.GetBytes(new string((char)('a' + w), 100 + i)));
        })).ToArray();
        var seen = new int[8];
        for (var i = 0; i < 8 * each; i++)
        {
            var frame = await b.ReadFrameAsync();
            var letter = frame.Payload[0];
            Assert.All(frame.Payload, c => Assert.Equal(letter, c));
            seen[letter - 'a']++;
        }
        await Task.WhenAll(writers);
        Assert.All(seen, n => Assert.Equal(each, n));
    }

    [Fact]
    public async Task ACleanCloseIsSeenAsEndOfStreamAndACutLineIsNot()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        var a = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var b = await Next(listener);
        await a.WriteAsync("bye"u8.ToArray());
        await a.CloseAsync();
        var buf = new byte[10];
        Assert.Equal(3, await b.ReadAsync(buf));
        Assert.Equal(0, await b.ReadAsync(buf)); // close_notify: a clean end

        var c = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var d = await Next(listener);
        c.Abort(); // the socket is closed with no close_notify
        var failure = await Assert.ThrowsAsync<SuperDropTlsException>(async () => await d.ReadAsync(buf));
        Assert.True(failure.Failure is SuperDropTlsFailure.EndedWithoutNotice or SuperDropTlsFailure.Network);
    }

    [Fact]
    public async Task AReadThatIsCancelledLeavesTheLineWorking()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var a = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var b = await Next(listener);
        using var cancel = new CancellationTokenSource(100);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(async () => await b.ReadAsync(new byte[10], cancel.Token));
        await a.WriteAsync("still here"u8.ToArray());
        var buf = new byte[10];
        await b.ReadExactlyAsync(buf);
        Assert.Equal("still here", System.Text.Encoding.ASCII.GetString(buf));
    }

    // ---- a client that is not ours ------------------------------------------------------------------------------------------

    private sealed class TestClient : DefaultTlsClient
    {
        private readonly Func<TlsContext, TlsCrypto, SuperDropIdentity?> credentials;
        private readonly string alpn;
        private readonly ProtocolVersion[]? versions;
        public TestClient(Func<TlsContext, TlsCrypto, SuperDropIdentity?> credentials, string alpn, ProtocolVersion[]? versions = null) : base(new BcTlsCrypto(new SecureRandom()))
        { this.credentials = credentials; this.alpn = alpn; this.versions = versions; }

        protected override ProtocolVersion[] GetSupportedVersions() => versions ?? ProtocolVersion.TLSv13.Only();
        protected override IList<ProtocolName> GetProtocolNames() => alpn.Length == 0 ? [] : [ProtocolName.AsUtf8Encoding(alpn)];
        protected override int[] GetSupportedCipherSuites() => [CipherSuite.TLS_AES_128_GCM_SHA256];
        public override TlsAuthentication GetAuthentication() => new Auth(this);
        private sealed class Auth(TestClient o) : TlsAuthentication
        {
            public void NotifyServerCertificate(TlsServerCertificate c) { }
            public TlsCredentials? GetClientCredentials(Org.BouncyCastle.Tls.CertificateRequest r)
            {
                var me = o.credentials(o.m_context, o.Crypto);
                if (me is null) return null;
                var crypto = (BcTlsCrypto)o.Crypto;
                var cert = new Certificate(r.GetCertificateRequestContext(), [new CertificateEntry(crypto.CreateCertificate(me.CertificateDer), null)]);
                return new BcDefaultTlsCredentialedSigner(new TlsCryptoParameters(o.m_context), crypto, me.BouncyCastlePrivateKey(), cert,
                    SignatureScheme.GetSignatureAndHashAlgorithm(SignatureScheme.ecdsa_secp256r1_sha256));
            }
        }
    }

    private static void ConnectWith(IPEndPoint to, TlsClient client)
    {
        using var tcp = new TcpClient();
        tcp.Connect(to);
        var protocol = new TlsClientProtocol(tcp.GetStream());
        protocol.Connect(client);
    }

    [Fact]
    public async Task ACorrectClientThatShowsNoCertificateIsRefused()
    {
        using var server = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        try { await Task.Run(() => ConnectWith(At(listener), new TestClient((_, _) => null, "superdrop/1"))); } catch (Exception) { } // a TLS 1.3 client may finish before the server's alert reaches it
        await Refusal(listener);
        Assert.Equal(0, listener.Handshakes);
        Assert.False(listener.Accepted.TryRead(out _));
    }

    [Fact]
    public async Task AWrongOrMissingAlpnIsRefusedOnBothSides()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await Assert.ThrowsAnyAsync<Exception>(() => Task.Run(() => ConnectWith(At(listener), new TestClient((_, _) => client, "http/1.1"))));
        await Assert.ThrowsAnyAsync<Exception>(() => Task.Run(() => ConnectWith(At(listener), new TestClient((_, _) => client, ""))));
        Assert.Equal(0, listener.Handshakes);
        Assert.False(listener.Accepted.TryRead(out _));
    }

    [Fact]
    public async Task ATlsTwelveClientIsRefusedAndOurClientRefusesATlsTwelveServer()
    {
        using var server = SuperDropIdentity.Generate();
        using var me = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        // the platform's own client speaks TLS 1.2 here (SslStream cannot do 1.3 on this Windows): it must not get a line
        using (var tcp = new TcpClient())
        {
            await tcp.ConnectAsync(At(listener));
            using var ssl = new SslStream(tcp.GetStream(), false, (_, _, _, _) => true);
            await Assert.ThrowsAnyAsync<Exception>(async () => await ssl.AuthenticateAsClientAsync(new SslClientAuthenticationOptions
            {
                TargetHost = "x",
                EnabledSslProtocols = System.Security.Authentication.SslProtocols.Tls12,
                ApplicationProtocols = [new SslApplicationProtocol("superdrop/1")],
                RemoteCertificateValidationCallback = (_, _, _, _) => true,
            }));
        }
        await Refusal(listener);
        Assert.Equal(0, listener.Handshakes);

        // and our client against a TLS 1.2-only server: refused, not downgraded
        var plain = new TcpListener(IPAddress.Loopback, 0);
        plain.Start();
        try
        {
            var accept = Task.Run(async () =>
            {
                using var s = await plain.AcceptTcpClientAsync();
                using var ssl = new SslStream(s.GetStream(), false);
                using var cert = System.Security.Cryptography.X509Certificates.X509CertificateLoader.LoadCertificate(me.CertificateDer);
                try
                {
                    var key = ECDsa.Create(); // a throwaway key and certificate; only the protocol version matters here
                    var request = new System.Security.Cryptography.X509Certificates.CertificateRequest("CN=x", key, HashAlgorithmName.SHA256);
                    using var throwaway = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
                    using var exportable = System.Security.Cryptography.X509Certificates.X509CertificateLoader.LoadPkcs12(throwaway.Export(System.Security.Cryptography.X509Certificates.X509ContentType.Pfx), null);
                    await ssl.AuthenticateAsServerAsync(new SslServerAuthenticationOptions { ServerCertificate = exportable, EnabledSslProtocols = System.Security.Authentication.SslProtocols.Tls12, ApplicationProtocols = [new SslApplicationProtocol("superdrop/1")] });
                }
                catch (Exception) { }
            });
            var failure = await Assert.ThrowsAsync<SuperDropTlsException>(() => SuperDropTlsConnector.ConnectAsync(me, (IPEndPoint)plain.LocalEndpoint, null));
            Assert.Equal(SuperDropTlsFailure.Protocol, failure.Failure);
            await accept;
        }
        finally { plain.Stop(); }
    }

    [Fact]
    public async Task GarbageAndASilentConnectionAreRefusedAndTheHandshakeEndsAfterItsTimeout()
    {
        using var server = SuperDropIdentity.Generate();
        await using var listener = Listen(server, handshake: TimeSpan.FromMilliseconds(700));
        using (var tcp = new TcpClient())
        {
            await tcp.ConnectAsync(At(listener));
            await tcp.GetStream().WriteAsync(RandomNumberGenerator.GetBytes(500));
            await Refusal(listener);
        }
        Assert.Equal(0, listener.Handshakes);
        var before = listener.Refused.Count;
        using var silent = new TcpClient();
        await silent.ConnectAsync(At(listener));
        var watch = Stopwatch.StartNew();
        while (listener.Refused.Count == before && watch.Elapsed < TimeSpan.FromSeconds(10)) await Task.Delay(20);
        Assert.Equal(SuperDropTlsFailure.Timeout, listener.Refused[^1].Failure);
        Assert.InRange(watch.Elapsed.TotalSeconds, 0.5, 5);
        Assert.Equal(0, listener.OpenLines); // the slot is free again
    }

    [Fact]
    public async Task AClientThatConnectsAndNeverAnswersTimesOutAndACancelIsACancel()
    {
        // a server that accepts TCP and says nothing
        var mute = new TcpListener(IPAddress.Loopback, 0);
        mute.Start();
        try
        {
            using var me = SuperDropIdentity.Generate();
            var endpoint = (IPEndPoint)mute.LocalEndpoint;
            var failure = await Assert.ThrowsAsync<SuperDropTlsException>(() => SuperDropTlsConnector.ConnectAsync(me, endpoint, null, new SuperDropTlsOptions { HandshakeTimeout = TimeSpan.FromMilliseconds(500) }));
            Assert.Equal(SuperDropTlsFailure.Timeout, failure.Failure);
            using var cancel = new CancellationTokenSource(200);
            var cancelled = await Assert.ThrowsAsync<SuperDropTlsException>(() => SuperDropTlsConnector.ConnectAsync(me, endpoint, null, null, cancel.Token));
            Assert.Equal(SuperDropTlsFailure.Cancelled, cancelled.Failure);
        }
        finally { mute.Stop(); }
    }

    [Fact]
    public async Task TheListenerKeepsAtMostTheLimitOfLinesAndFreesASlotWhenOneEnds()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server, max: 2);
        var l1 = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        var s1 = await Next(listener);
        var l2 = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        var s2 = await Next(listener);
        await Assert.ThrowsAsync<SuperDropTlsException>(() => SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id));
        Assert.Contains(listener.Refused, r => r.Failure == SuperDropTlsFailure.Busy);
        s1.Abort();
        l1.Abort();
        var again = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        again.Abort();
        l2.Abort();
        s2.Abort();
    }

    [Fact]
    public async Task ThePreferredPortIsTriedFirstAndAnyPortWhenItIsTaken()
    {
        using var server = SuperDropIdentity.Generate();
        var probe = new TcpListener(IPAddress.Loopback, 0);
        probe.Start();
        var taken = ((IPEndPoint)probe.LocalEndpoint).Port;
        try
        {
            await using var listener = new SuperDropTlsListener(server, new SuperDropTlsListenerOptions { LoopbackOnly = true, PreferredPort = taken });
            Assert.NotEqual(taken, listener.Port);
            Assert.False(listener.IsDefaultPort);
        }
        finally { probe.Stop(); }
        await using var free = new SuperDropTlsListener(server, new SuperDropTlsListenerOptions { LoopbackOnly = true, PreferredPort = taken });
        Assert.Equal(taken, free.Port);
        Assert.True(free.IsDefaultPort);
    }

    [Fact]
    public async Task TheLastMessageSurvivesAClosingSideThatStillHasUnreadBytes()
    {
        // B has unread incoming data when it closes. Closing a socket with unread bytes makes Windows send a reset, and A would lose "saved":
        // so CloseAsync reads and discards until the other side ends.
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var a = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var b = await Next(listener);
        await a.WriteAsync(new byte[200 * 1024]); // B never reads these
        await b.WriteFrameAsync(1, "{\"t\":\"saved\"}"u8.ToArray());
        var closing = Task.Run(async () => await b.CloseAsync());
        await Task.Delay(100); // B has said close_notify and is discarding
        var buffer = new byte[16];
        await a.ReadExactlyAsync(buffer.AsMemory(0, 4)); // A still reads the whole last frame
        var length = System.Buffers.Binary.BinaryPrimitives.ReadUInt32BigEndian(buffer);
        var rest = new byte[length];
        await a.ReadExactlyAsync(rest);
        Assert.Equal("{\"t\":\"saved\"}", System.Text.Encoding.UTF8.GetString(rest, 1, rest.Length - 1));
        Assert.Equal(0, await a.ReadAsync(buffer)); // then the end, said properly
        await a.CloseAsync();
        await closing.WaitAsync(TimeSpan.FromSeconds(5));
    }

    [Fact]
    public async Task APingNeverLandsInTheMiddleOfAnotherTasksDataFrame()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var a = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var b = await Next(listener);
        const int dataFrames = 40, pings = 400;
        var data = Task.Run(async () =>
        {
            var chunk = new byte[SuperDropTlsLine.MaxSendDataBytes];
            for (var i = 0; i < dataFrames; i++) { Array.Fill(chunk, (byte)i); await a.WriteDataFrameAsync(i * (long)chunk.Length, chunk); }
        });
        var ping = Task.Run(async () => { for (var i = 0; i < pings; i++) { await a.WriteFrameAsync(1, "{\"t\":\"ping\"}"u8.ToArray()); await Task.Yield(); } });
        int seenData = 0, seenPing = 0;
        while (seenData < dataFrames || seenPing < pings)
        {
            var frame = await b.ReadFrameAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(30));
            if (frame.Type == 2)
            {
                Assert.Equal(8 + SuperDropTlsLine.MaxSendDataBytes, frame.Payload.Length);
                Assert.Equal(seenData * (long)SuperDropTlsLine.MaxSendDataBytes, System.Buffers.Binary.BinaryPrimitives.ReadInt64BigEndian(frame.Payload));
                Assert.All(frame.Payload.Skip(8), x => Assert.Equal((byte)seenData, x));
                seenData++;
            }
            else { Assert.Equal("{\"t\":\"ping\"}", System.Text.Encoding.UTF8.GetString(frame.Payload)); seenPing++; }
        }
        await Task.WhenAll(data, ping);
        await Assert.ThrowsAsync<ArgumentOutOfRangeException>(async () => await a.WriteDataFrameAsync(0, new byte[SuperDropTlsLine.MaxSendDataBytes + 1]));
    }

    [Fact]
    public async Task SilenceIsCountedInBytesNotInWholeFrames()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        await using var a = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var b = await Next(listener);
        // one 4 KiB frame sent as 40 small pieces over 1.2 s: the line is never silent for long although no whole frame arrives
        var header = new byte[5];
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(header, 1 + 4000);
        header[4] = 1;
        var slow = Task.Run(async () =>
        {
            await a.WriteAsync(header);
            for (var i = 0; i < 40; i++) { await a.WriteAsync(new byte[100]); await Task.Delay(30); }
        });
        var worst = TimeSpan.Zero;
        var reading = b.ReadFrameAsync().AsTask();
        while (!slow.IsCompleted) { worst = worst < b.SilentFor ? b.SilentFor : worst; await Task.Delay(10); }
        await reading;
        Assert.True(worst < TimeSpan.FromMilliseconds(400), "silent for " + worst);
        await Task.Delay(700);
        Assert.True(b.SilentFor >= TimeSpan.FromMilliseconds(600), "silent for " + b.SilentFor);
    }

    [Fact]
    public async Task NoSessionTicketIsIssuedInEitherRole()
    {
        using var server = SuperDropIdentity.Generate();
        using var client = SuperDropIdentity.Generate();
        await using var listener = Listen(server);
        // a client of another make: after the handshake the server must send nothing more of its own (a ticket would sit unread in the socket)
        using var tcp = new TcpClient();
        await tcp.ConnectAsync(At(listener));
        var protocol = new TlsClientProtocol(tcp.GetStream());
        protocol.Connect(new TestClient((_, _) => client, "superdrop/1"));
        await Task.Delay(500);
        Assert.Equal(0, tcp.Available);
        // and our own client keeps nothing to resume with: a second line from the same engine starts from nothing (checked by the server: two full handshakes)
        await using var l1 = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        await using var l2 = await SuperDropTlsConnector.ConnectAsync(client, At(listener), server.Id);
        var until = DateTime.UtcNow.AddSeconds(5);
        while (listener.Handshakes < 3 && DateTime.UtcNow < until) await Task.Delay(20);
        Assert.Equal(3, listener.Handshakes);
    }
}
