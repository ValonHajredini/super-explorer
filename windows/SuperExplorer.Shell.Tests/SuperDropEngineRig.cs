using System.Net;
using System.Net.Sockets;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

/// <summary>One computer of a test: its own identity, user data, inbox and engine, listening on loopback. Real TLS, real files.</summary>
public sealed class EngineNode : IAsyncDisposable
{
    public required string Name { get; init; }
    public required SuperDropIdentity Identity { get; init; }
    public required TempFolder User { get; init; }
    public required TempFolder Inbox { get; init; }
    public SuperDropEngine Engine { get; set; } = null!;
    public required SuperDropEngineOptions Options { get; init; }
    /// <summary>Where this computer finds another one, when it is not the engine's own port (a proxy that can cut the line).</summary>
    public Dictionary<SuperDropId, int> Routes { get; } = [];
    public required SuperDropTrustStore Trust { get; init; }
    public required SuperDropAdmitter Admitter { get; init; }
    public required EngineRig Rig { get; init; }
    public SuperDropId Id => Identity.Id;
    public int Port => Engine.Port;
    public List<SuperDropIncoming> Questions { get; } = [];
    public SuperDropVisibility Mode { get; set; } = SuperDropVisibility.Everyone;

    /// <summary>The process is killed (nothing is written or removed any more) and started again over the same folders and key.</summary>
    public async Task CrashAndRestartAsync()
    {
        await Engine.CrashForTestAsync();
        Engine = new SuperDropEngine(Options);
        Engine.QuestionAsked += q => { lock (Questions) Questions.Add(q); };
        await Engine.StartAsync();
        Rig.Point(Id, Engine.Port);
    }

    /// <summary>The app is quit (a pause) and started again over the same folders and key: a new process in everything but the name.</summary>
    public async Task RestartAsync()
    {
        await Engine.PauseAllAsync();
        await Engine.DisposeAsync();
        Engine = new SuperDropEngine(Options);
        Engine.QuestionAsked += q => { lock (Questions) Questions.Add(q); };
        await Engine.StartAsync();
        Rig.Point(Id, Engine.Port);
    }

    public async ValueTask DisposeAsync()
    {
        await Engine.DisposeAsync();
        Identity.Dispose();
        User.Dispose();
        Inbox.Dispose();
    }

    /// <summary>The cards that asked and are still waiting.</summary>
    public async Task<SuperDropIncoming> NextQuestionAsync(int skip = 0, int seconds = 20)
    {
        await EngineRig.WaitAsync(() => Questions.Count > skip, $"{Name}: a question", seconds);
        return Questions[skip];
    }

    public SuperDropOutgoing Send(EngineNode to, params string[] paths) => Engine.Send(to.Id, paths);
}

public sealed class EngineRig : IAsyncDisposable
{
    private readonly List<EngineNode> _nodes = [];
    private readonly Dictionary<SuperDropId, int> _ports = [];
    private readonly List<string> _folders = [];

    public IReadOnlyList<EngineNode> Nodes => _nodes;

    public async Task<EngineNode> NodeAsync(string name, SuperDropEngineCapabilities? caps = null, SuperDropEngineTimings? timings = null, Func<string, SuperDropVolumeFacts>? volume = null,
        Func<DateTimeOffset>? clock = null, bool start = true, IReadOnlyList<int>? protocols = null, string? appVersion = null, bool throwing = false, bool later = false)
    {
        var identity = SuperDropIdentity.Generate();
        var user = new TempFolder();
        var inbox = new TempFolder();
        var files = new SuperDropJsonFiles(user.Path);
        var trust = new SuperDropTrustStore(files);
        EngineNode? node = null;
        var admitter = new SuperDropAdmitter(trust, clock ?? (() => DateTimeOffset.UtcNow), () => node?.Mode ?? SuperDropVisibility.Everyone);
        var options = new SuperDropEngineOptions
        {
            Identity = identity,
            Name = () => throwing ? throw new InvalidOperationException("name") : name,
            AnswerUnknownResumeAsLater = later,
            Endpoints = id => throwing ? throw new InvalidOperationException("endpoints") : node!.Routes.TryGetValue(id, out var routed) ? [new SuperDropEndpoint(IPAddress.Loopback, routed, SuperDropRoadKind.Other)]
                : _ports.TryGetValue(id, out var port) ? [new SuperDropEndpoint(IPAddress.Loopback, port, SuperDropRoadKind.Other)] : [],
            KnownPeer = id => throwing ? throw new InvalidOperationException("known") : _nodes.FirstOrDefault(n => n.Id == id) is { } n ? new SuperDropPeerRef(n.Id, n.Name, "windows") : null,
            Admitter = admitter,
            Trust = trust,
            ReceiveFolder = () => throwing ? throw new InvalidOperationException("folder") : inbox.Path,
            UserDataFolder = user.Path,
            LoopbackOnly = true,
            Capabilities = caps ?? SuperDropEngineCapabilities.Default,
            Timings = timings ?? new SuperDropEngineTimings(),
            Volume = volume,
            Protocols = protocols ?? [1],
            AppVersion = appVersion,
            Clock = throwing ? () => throw new InvalidOperationException("clock") : clock ?? (() => DateTimeOffset.UtcNow),
        };
        var engine = new SuperDropEngine(options);
        node = new EngineNode { Name = name, Identity = identity, User = user, Inbox = inbox, Engine = engine, Options = options, Trust = trust, Admitter = admitter, Rig = this };
        engine.QuestionAsked += q => { lock (node.Questions) node.Questions.Add(q); };
        if (start)
        {
            await engine.StartAsync();
            _ports[identity.Id] = engine.Port;
        }
        _nodes.Add(node);
        return node;
    }

    /// <summary>A folder for fixtures, removed with the rig.</summary>
    public TempFolder Folder() { var f = new TempFolder(); _folders.Add(f.Path); _disposables.Add(f); return f; }
    private readonly List<IDisposable> _disposables = [];

    public void Point(SuperDropId id, int port) => _ports[id] = port;
    public int PortOf(SuperDropId id) => _ports[id];

    /// <summary>A relay on loopback between <paramref name="from"/> and <paramref name="to"/>: the line goes through it, and a test can cut it, stall it or slow it down.</summary>
    public LineProxy Proxy(EngineNode from, EngineNode to, long bytesPerSecond = 0)
    {
        var proxy = new LineProxy(() => _ports[to.Id], bytesPerSecond);
        from.Routes[to.Id] = proxy.Port;
        _proxies.Add(proxy);
        return proxy;
    }
    private readonly List<LineProxy> _proxies = [];

    public static async Task WaitAsync(Func<bool> condition, string what, int seconds = 20)
    {
        var deadline = DateTime.UtcNow.AddSeconds(seconds);
        while (DateTime.UtcNow < deadline)
        {
            if (condition()) return;
            await Task.Delay(10);
        }
        if (!condition()) throw new TimeoutException($"Waited {seconds} s for: {what}");
    }

    public async ValueTask DisposeAsync()
    {
        foreach (var proxy in _proxies) await proxy.DisposeAsync();
        foreach (var node in _nodes) await node.DisposeAsync();
        foreach (var d in _disposables) d.Dispose();
    }

    /// <summary>Is everything under <paramref name="a"/> also under <paramref name="b"/>, byte for byte, and nothing else?</summary>
    public static void AssertSameTree(string a, string b)
    {
        var left = Directory.EnumerateFileSystemEntries(a, "*", SearchOption.AllDirectories).Select(p => Path.GetRelativePath(a, p)).Order().ToList();
        var right = Directory.EnumerateFileSystemEntries(b, "*", SearchOption.AllDirectories).Select(p => Path.GetRelativePath(b, p)).Order().ToList();
        Assert.Equal(left, right);
        foreach (var rel in left)
        {
            var pa = Path.Combine(a, rel);
            if (File.Exists(pa)) Assert.True(File.ReadAllBytes(pa).AsSpan().SequenceEqual(File.ReadAllBytes(Path.Combine(b, rel))), "differs: " + rel);
        }
    }

    /// <summary>What is left in an inbox: nothing but what arrived (no working folder, no leftover).</summary>
    public static IReadOnlyList<string> Left(string inbox) => Directory.EnumerateFileSystemEntries(inbox, "*", SearchOption.AllDirectories).Select(p => Path.GetRelativePath(inbox, p)).Order().ToList();
}

/// <summary>A peer written by hand on the real TLS line: it speaks the frames itself, so a test can break any rule of the rule book.</summary>
public sealed class RawPeer : IAsyncDisposable
{
    public SuperDropTlsLine Line { get; }
    public SuperDropIdentity Identity { get; }
    private readonly bool _ownsIdentity;

    private RawPeer(SuperDropTlsLine line, SuperDropIdentity identity, bool owns) { Line = line; Identity = identity; _ownsIdentity = owns; }

    public static async Task<RawPeer> ConnectAsync(EngineNode to, SuperDropIdentity? identity = null, SuperDropId? expected = null)
    {
        var own = identity is null;
        identity ??= SuperDropIdentity.Generate();
        var line = await SuperDropTlsConnector.ConnectAsync(identity, new IPEndPoint(IPAddress.Loopback, to.Port), expected ?? to.Id);
        return new RawPeer(line, identity, own);
    }

    public ValueTask Send(SuperDropMessage message) => Line.WriteFrameAsync(SuperDropRawFrame.Control, SuperDropMessages.Encode(message));
    public ValueTask SendJson(string json) => Line.WriteFrameAsync(SuperDropRawFrame.Control, System.Text.Encoding.UTF8.GetBytes(json));
    public ValueTask SendData(long offset, byte[] bytes) => Line.WriteDataFrameAsync(offset, bytes);
    public ValueTask SendHello(string name = "Raw", string os = "windows", bool resume = false, bool pair = false, int lines = 1) =>
        Send(new SuperDropMessage.Hello([1], name, os) { CanResume = resume, CanPair = pair, Lines = lines });

    /// <summary>The next message, or null when the line was closed or nothing came in time.</summary>
    public async Task<SuperDropMessage?> ReadAsync(int seconds = 10)
    {
        using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(seconds));
        while (true)
        {
            try
            {
                var item = await SuperDropWire.ReadAsync(Line, cancel.Token);
                if (item.Kind == WireKind.Message) return item.Message;
                if (item.Kind != WireKind.Data) return null;
            }
            catch (OperationCanceledException) { return null; }
        }
    }

    public async Task<T> ExpectAsync<T>(int seconds = 10) where T : SuperDropMessage
    {
        while (true)
        {
            var message = await ReadAsync(seconds) ?? throw new TimeoutException($"Expected {typeof(T).Name}, got the end of the line");
            if (message is T wanted) return wanted;
            if (message is SuperDropMessage.Ping) continue;
            throw new Xunit.Sdk.XunitException($"Expected {typeof(T).Name}, got {message}");
        }
    }

    /// <summary>Does the other side close the line within the time (no message but pings may come first)?</summary>
    public async Task<bool> ClosedAsync(int seconds = 10)
    {
        var deadline = DateTime.UtcNow.AddSeconds(seconds);
        while (DateTime.UtcNow < deadline)
        {
            var left = Math.Max(1, (int)(deadline - DateTime.UtcNow).TotalSeconds);
            using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(left));
            try
            {
                var item = await SuperDropWire.ReadAsync(Line, cancel.Token);
                if (item.Kind is WireKind.Closed or WireKind.Broken or WireKind.Malformed) return true;
            }
            catch (OperationCanceledException) { return false; }
        }
        return false;
    }

    /// <summary>The offer for what a test lists, and the parts.</summary>
    public static (SuperDropMessage.Offer Offer, IReadOnlyList<SuperDropMessage.ListPart> Parts) Offer(IReadOnlyList<SuperDropEntry> entries, string id = "0123456789abcdef0123456789abcdef", long? declaredSize = null)
    {
        var files = entries.Count(e => e.Kind == SuperDropEntryKind.File);
        var folders = entries.Count(e => e.Kind == SuperDropEntryKind.Folder);
        var size = entries.Sum(e => e.StreamSize);
        var tops = entries.Where(e => !e.Path.Contains('/')).ToList();
        var offer = new SuperDropMessage.Offer(id, files, folders, declaredSize ?? size, tops.Count, tops.Take(20).Select(e => new SuperDropOfferItem(e.Path, e.Kind == SuperDropEntryKind.Folder)).ToList())
        {
            Largest = entries.Where(e => e.Kind == SuperDropEntryKind.File).Select(e => e.Size).DefaultIfEmpty(0).Max(),
        };
        return (offer, SuperDropMessages.SplitList(id, entries));
    }

    public async ValueTask DisposeAsync()
    {
        Line.Abort();
        if (_ownsIdentity) Identity.Dispose();
        await Task.CompletedTask;
    }
}


/// <summary>A TCP relay in the middle of a line. The bytes are the TLS bytes untouched: the two computers still prove who they are to each other.</summary>
public sealed class LineProxy : IAsyncDisposable
{
    private readonly TcpListener _listener = new(IPAddress.Loopback, 0);
    private readonly Func<int> _target;
    private readonly long _bytesPerSecond;
    private readonly List<TcpClient> _live = [];
    private readonly CancellationTokenSource _stop = new();
    private long _up, _down;

    public LineProxy(Func<int> target, long bytesPerSecond)
    {
        _target = target;
        _bytesPerSecond = bytesPerSecond;
        _listener.Start();
        Port = ((IPEndPoint)_listener.LocalEndpoint).Port;
        _ = Task.Run(AcceptAsync);
    }

    public int Port { get; }
    /// <summary>True: new connections are refused at once and the live ones were cut.</summary>
    public bool Down { get; private set; }
    /// <summary>True: bytes are held back, the connections stay open (a line that has gone silent).</summary>
    public volatile bool Stalled;
    /// <summary>Bytes that went from the one that connected to the other one, and back.</summary>
    public long Up => Interlocked.Read(ref _up);
    public long DownBytes => Interlocked.Read(ref _down);
    public int Connections { get; private set; }

    public void Cut()
    {
        Down = true;
        lock (_live) { foreach (var c in _live) { try { c.Client.LingerState = new LingerOption(true, 0); c.Close(); } catch (Exception) { } } _live.Clear(); }
    }

    public void Restore() => Down = false;

    private async Task AcceptAsync()
    {
        try
        {
            while (!_stop.IsCancellationRequested)
            {
                var client = await _listener.AcceptTcpClientAsync(_stop.Token);
                if (Down) { try { client.Client.LingerState = new LingerOption(true, 0); client.Close(); } catch (Exception) { } continue; }
                _ = Task.Run(() => RelayAsync(client));
            }
        }
        catch (Exception) { }
    }

    private async Task RelayAsync(TcpClient client)
    {
        var server = new TcpClient();
        try
        {
            await server.ConnectAsync(IPAddress.Loopback, _target(), _stop.Token);
            lock (_live) { _live.Add(client); _live.Add(server); }
            Connections++;
            await Task.WhenAny(Pump(client, server, true), Pump(server, client, false));
        }
        catch (Exception) { }
        finally { try { client.Close(); } catch (Exception) { } try { server.Close(); } catch (Exception) { } }
    }

    private async Task Pump(TcpClient from, TcpClient to, bool up)
    {
        var buffer = new byte[64 * 1024];
        var started = Environment.TickCount64;
        long sent = 0;
        var source = from.GetStream();
        var target = to.GetStream();
        while (!_stop.IsCancellationRequested)
        {
            var read = await source.ReadAsync(buffer, _stop.Token);
            if (read == 0) return;
            while (Stalled && !_stop.IsCancellationRequested) await Task.Delay(20);
            if (_bytesPerSecond > 0 && up)
            {
                sent += read;
                var due = sent * 1000 / _bytesPerSecond - (Environment.TickCount64 - started);
                if (due > 0) await Task.Delay((int)due);
            }
            await target.WriteAsync(buffer.AsMemory(0, read), _stop.Token);
            Interlocked.Add(ref up ? ref _up : ref _down, read);
        }
    }

    public async ValueTask DisposeAsync()
    {
        _stop.Cancel();
        _listener.Stop();
        Cut();
        await Task.CompletedTask;
    }
}
