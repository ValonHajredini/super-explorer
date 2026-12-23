using System.Net;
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
    public required SuperDropEngine Engine { get; init; }
    public required SuperDropTrustStore Trust { get; init; }
    public required SuperDropAdmitter Admitter { get; init; }
    public required EngineRig Rig { get; init; }
    public SuperDropId Id => Identity.Id;
    public int Port => Engine.Port;
    public List<SuperDropIncoming> Questions { get; } = [];
    public SuperDropVisibility Mode { get; set; } = SuperDropVisibility.Everyone;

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
        Func<DateTimeOffset>? clock = null, bool start = true)
    {
        var identity = SuperDropIdentity.Generate();
        var user = new TempFolder();
        var inbox = new TempFolder();
        var files = new SuperDropJsonFiles(user.Path);
        var trust = new SuperDropTrustStore(files);
        EngineNode? node = null;
        var admitter = new SuperDropAdmitter(trust, clock ?? (() => DateTimeOffset.UtcNow), () => node?.Mode ?? SuperDropVisibility.Everyone);
        var engine = new SuperDropEngine(new SuperDropEngineOptions
        {
            Identity = identity,
            Name = () => name,
            Endpoints = id => _ports.TryGetValue(id, out var port) ? [new SuperDropEndpoint(IPAddress.Loopback, port, SuperDropRoadKind.Other)] : [],
            KnownPeer = id => _nodes.FirstOrDefault(n => n.Id == id) is { } n ? new SuperDropPeerRef(n.Id, n.Name, "windows") : null,
            Admitter = admitter,
            Trust = trust,
            ReceiveFolder = () => inbox.Path,
            UserDataFolder = user.Path,
            LoopbackOnly = true,
            Capabilities = caps ?? SuperDropEngineCapabilities.None,
            Timings = timings ?? new SuperDropEngineTimings(),
            Volume = volume,
            Clock = clock ?? (() => DateTimeOffset.UtcNow),
        });
        node = new EngineNode { Name = name, Identity = identity, User = user, Inbox = inbox, Engine = engine, Trust = trust, Admitter = admitter, Rig = this };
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
