using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>What this process says it can do in its hello (§9.2). A member is true only when its section works completely (brief, "Capabilities are earned").</summary>
public sealed record SuperDropEngineCapabilities
{
    public bool Resume { get; init; } = true;
    public bool Pair { get; init; } = true;
    /// <summary>1 … 4 (more than 1 needs <see cref="Resume"/>).</summary>
    public int Lines { get; init; } = 1;
    /// <summary>What this process really does today.</summary>
    public static readonly SuperDropEngineCapabilities Default = new();
    /// <summary>Says nothing of pairing, resume or lines: a bare NB2-style computer (tests of the plain conversation).</summary>
    public static readonly SuperDropEngineCapabilities None = new() { Pair = false, Resume = false };
}

/// <summary>Waits, in one place so tests can make them short. The defaults are the rule book's.</summary>
public sealed class SuperDropEngineTimings
{
    public TimeSpan Hello { get; init; } = TimeSpan.FromSeconds(SuperDropReceiving.HelloSeconds);
    /// <summary>How long a question waits for the person (§9.6).</summary>
    public TimeSpan Answer { get; init; } = TimeSpan.FromSeconds(SuperDropReceiving.AnswerSeconds);
    /// <summary>Silence that ends a line without §13 (§9.3 rule 12).</summary>
    public TimeSpan Idle { get; init; } = TimeSpan.FromSeconds(SuperDropReceiving.IdleSeconds);
    /// <summary>With §13: a line silent this long (bytes, not frames) is dead; pings go this often.</summary>
    public TimeSpan Dead { get; init; } = TimeSpan.FromSeconds(SuperDropResume.DeadSeconds);
    public TimeSpan Ping { get; init; } = TimeSpan.FromSeconds(SuperDropResume.PingSeconds);
    public TimeSpan Pairing { get; init; } = TimeSpan.FromMinutes(2);
    /// <summary>How often a session looks at its clocks.</summary>
    public TimeSpan Tick { get; init; } = TimeSpan.FromMilliseconds(100);
    /// <summary>A paused transfer's wait before attempt n (0 = the first retry).</summary>
    public Func<int, TimeSpan> RetryDelay { get; init; } = n => TimeSpan.FromSeconds(SuperDropResume.RetryDelay(n));
    public TimeSpan ContactLimit { get; init; } = SuperDropResume.ContactLimit;
}

/// <summary>Everything the engine is given. No app type, no UI type: the app and the tray helper both make one.</summary>
public sealed class SuperDropEngineOptions
{
    public required SuperDropIdentity Identity { get; init; }
    /// <summary>The name this computer says in its hello (read at each line, so a rename takes effect).</summary>
    public required Func<string> Name { get => () => Safe(_name, "Windows PC"); init => _name = value; }
    private Func<string> _name = () => "";
    private static T Safe<T>(Func<T> f, T fallback) { try { return f() ?? fallback; } catch (Exception) { return fallback; } }
    public string Os { get; init; } = "win";
    /// <summary>The roads to a found computer, from discovery or a typed address (best first). Empty = not reachable.</summary>
    public required Func<SuperDropId, IReadOnlyList<SuperDropEndpoint>> Endpoints { get => id => Safe(() => _endpoints(id), (IReadOnlyList<SuperDropEndpoint>)[]); init => _endpoints = value; }
    private Func<SuperDropId, IReadOnlyList<SuperDropEndpoint>> _endpoints = _ => [];
    /// <summary>A computer that is only drawn from the helper's cache has no live endpoint yet: a send waits here (at most 8 s, w_59) for discovery to find one. Null = never waits.</summary>
    public Func<SuperDropId, CancellationToken, Task>? WaitForEndpoint { get => _wait is null ? null : async (id, ct) => { try { await _wait(id, ct).ConfigureAwait(false); } catch (Exception e) when (e is not OperationCanceledException) { } }; init => _wait = value; }
    private Func<SuperDropId, CancellationToken, Task>? _wait;
    /// <summary>What the map knows of a computer (name, system); null = not on the map.</summary>
    public Func<SuperDropId, SuperDropPeerRef?>? KnownPeer { get => _known is null ? null : id => { try { return _known(id); } catch (Exception) { return null; } }; init => _known = value; }
    private Func<SuperDropId, SuperDropPeerRef?>? _known;
    public required SuperDropAdmitter Admitter { get; init; }
    public required SuperDropTrustStore Trust { get; init; }
    /// <summary>Where received items land: asked at each question (§16.6 resolves it).</summary>
    public required Func<string> ReceiveFolder { get => () => { try { return _receive(); } catch (Exception) { return Path.Combine(UserDataFolder, "superdrop", "received"); } }; init => _receive = value; }
    private Func<string> _receive = () => "";
    /// <summary>The user data folder: the engine keeps its records, ledger and finished list under <c>superdrop</c> in it.</summary>
    public required string UserDataFolder { get; init; }
    public Func<DateTimeOffset> Clock { get => () => Safe(_clock, DateTimeOffset.UtcNow); init => _clock = value; }
    private Func<DateTimeOffset> _clock = () => DateTimeOffset.UtcNow;
    public SuperDropEngineCapabilities Capabilities { get; init; } = SuperDropEngineCapabilities.Default;
    public SuperDropEngineTimings Timings { get; init; } = new();
    public SuperDropNameRules ReceiveRules { get; init; } = SuperDropNameRules.Windows;
    /// <summary>true = the listener is on 127.0.0.1 only (tests, e2e).</summary>
    public bool LoopbackOnly { get; init; }
    public int? PreferredPort { get; init; }
    public string? AppVersion { get; init; }
    /// <summary>The protocol numbers this computer speaks (§19.5). Today [1]; a test makes an older or newer computer.</summary>
    public IReadOnlyList<int> Protocols { get; init; } = [1];
    /// <summary>Random numbers (transfer ids, nonces, line tokens). Tests can fix them.</summary>
    public ISuperDropRandom Random { get; init; } = SuperDropSystemRandom.Instance;
    /// <summary>Told when a power request is needed (true) or not (false). Default: SetThreadExecutionState (keeps Windows awake while a transfer runs).</summary>
    public ISuperDropKeepAwake? KeepAwake { get; init; }
    /// <summary>Space and the biggest file of the volume receiving: default reads the disk. A test can stand in.</summary>
    public Func<string, SuperDropVolumeFacts>? Volume { get => _volume is null ? null : path => { try { return _volume(path); } catch (Exception) { return SuperDropVolume.Read(path); } }; init => _volume = value; }
    private Func<string, SuperDropVolumeFacts>? _volume;
    /// <summary>The helper's engine (§13.8): a resume for a transfer this engine does not hold is answered <c>later</c> (the app may hold it), not <c>unknown</c>. Default off.</summary>
    public bool AnswerUnknownResumeAsLater { get; init; }
    /// <summary>NB13 (§20.4): takes the lines whose hello says <c>sig:1</c> (a signal line: tokens, keys, <c>near</c>), before any question exists. Null = none are taken.</summary>
    public ISuperDropSignalHost? SignalHost { get; init; }
    /// <summary>NB16 (§23.8): a ticket the sender presents with its offer. True once, for that sender and that offer: the question is not asked a second time. Null = no tickets.</summary>
    public Func<SuperDropId, SuperDropMessage.Offer, bool>? TicketSpender { get; init; }
}

/// <summary>Keeps Windows awake while something is going on.</summary>
public interface ISuperDropKeepAwake
{
    /// <summary>One more transfer needs the PC awake; dispose to let go.</summary>
    IDisposable Hold();
}
