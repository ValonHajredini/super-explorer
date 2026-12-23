using System.Diagnostics;
using System.Net;
using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>
/// Tests only (<c>SE_SUPERDROP_NETWORK_DIR</c> with <c>SE_E2E=1</c>): a shared folder is the "network", exactly as the Mac's <c>SuperDropDirectoryTransport</c>
/// has it. <c>&lt;folder&gt;\&lt;ID compact&gt;.json</c> = <c>{"txt": base64 of the TXT wire form, "port": n, "pid": n, "roads": [{"kind": "cable|wifi|other", "port": n}]}</c>.
/// Every app writes its own file (atomically) and removes it on withdrawal; it reads the others' by watching the folder plus a one-second look that also drops
/// the files of processes that are gone (a killed app leaves its file behind). Everything is on 127.0.0.1: no listener outside loopback is ever needed.
/// </summary>
public sealed class SuperDropDirectoryTransport : ISuperDropTransport
{
    private readonly string _folder;
    private readonly TimeSpan _poll;
    private readonly object _lock = new();
    private readonly Dictionary<string, (string Json, SuperDropFoundService Service)> _known = [];
    private readonly List<(SuperDropRoadKind Kind, int Port)> _roads = [];
    private FileSystemWatcher? _watcher;
    private Timer? _timer;
    private string? _ownFile;
    private string? _ownServiceName;
    private bool _browsing, _disposed;
    private SuperDropTransportStatus _status = new(false, false);

    public SuperDropDirectoryTransport(string folder, TimeSpan? poll = null)
    {
        _folder = folder;
        _poll = poll ?? TimeSpan.FromSeconds(1);
    }

    public event Action<SuperDropFoundService>? Found;
    public event Action<string>? Gone;
    public event Action<SuperDropTransportStatus>? StatusChanged;
    public SuperDropTransportStatus Status => _status;

    /// <summary>Declares the roads this computer is on (a test: each is a listener of its own); written into the next announcement. Empty = none told.</summary>
    public void SetRoads(IEnumerable<(SuperDropRoadKind Kind, int Port)> roads)
    {
        lock (_lock) { _roads.Clear(); _roads.AddRange(roads); }
    }

    public void StartBrowsing()
    {
        lock (_lock)
        {
            if (_browsing || _disposed) return;
            _browsing = true;
        }
        Directory.CreateDirectory(_folder);
        try
        {
            _watcher = new FileSystemWatcher(_folder, "*.json") { NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite | NotifyFilters.CreationTime, EnableRaisingEvents = true };
            _watcher.Created += (_, _) => Read();
            _watcher.Changed += (_, _) => Read();
            _watcher.Deleted += (_, _) => Read();
            _watcher.Renamed += (_, _) => Read();
        }
        catch (Exception e) when (e is IOException or ArgumentException or PlatformNotSupportedException) { _watcher = null; }
        _timer = new Timer(_ => Read(), null, TimeSpan.Zero, _poll);
        SetStatus(s => s with { Browsing = true });
    }

    public Task AnnounceAsync(SuperDropId id, byte[] txt, int port, CancellationToken cancel = default)
    {
        Directory.CreateDirectory(_folder);
        string json;
        lock (_lock)
        {
            using var stream = new MemoryStream();
            using (var w = new Utf8JsonWriter(stream))
            {
                w.WriteStartObject();
                w.WriteString("txt", Convert.ToBase64String(txt));
                w.WriteNumber("port", port);
                w.WriteNumber("pid", Environment.ProcessId);
                if (_roads.Count > 0)
                {
                    w.WriteStartArray("roads");
                    foreach (var (kind, roadPort) in _roads) { w.WriteStartObject(); w.WriteString("kind", SuperDropRoads.Token(kind)); w.WriteNumber("port", roadPort); w.WriteEndObject(); }
                    w.WriteEndArray();
                }
                w.WriteEndObject();
            }
            json = System.Text.Encoding.UTF8.GetString(stream.ToArray());
            _ownFile = Path.Combine(_folder, id.Compact + ".json");
            _ownServiceName = id.InstanceName;
        }
        var temporary = Path.Combine(_folder, "." + Guid.NewGuid().ToString("N") + ".tmp"); // not *.json: no reader ever sees half of it
        File.WriteAllText(temporary, json);
        SuperDropFileIo.Replace(temporary, _ownFile!);
        SetStatus(s => s with { Announcing = true, Problem = null });
        return Task.CompletedTask;
    }

    public Task WithdrawAsync(CancellationToken cancel = default)
    {
        string? file;
        lock (_lock) { file = _ownFile; _ownFile = null; }
        if (file is not null) { try { File.Delete(file); } catch (IOException) { } }
        SetStatus(s => s with { Announcing = false });
        return Task.CompletedTask;
    }

    private void Read()
    {
        List<(string Name, string Json, SuperDropFoundService? Service)> changed = [];
        List<string> gone = [];
        lock (_lock)
        {
            if (_disposed || !_browsing) return;
            var seen = new HashSet<string>();
            IEnumerable<string> files;
            try { files = Directory.EnumerateFiles(_folder, "*.json").OrderBy(f => f, StringComparer.Ordinal).ToList(); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or DirectoryNotFoundException) { files = []; }
            foreach (var file in files)
            {
                var name = Path.GetFileNameWithoutExtension(file);
                string json;
                try { json = SuperDropFileIo.ReadAllText(file); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { if (_known.ContainsKey(name)) seen.Add(name); continue; }
                var service = Parse("SD-" + name, json);
                if (service is null) continue;
                seen.Add(name);
                if (_known.TryGetValue(name, out var before) && before.Json == json) continue;
                _known[name] = (json, service);
                changed.Add((name, json, service));
            }
            foreach (var name in _known.Keys.Where(k => !seen.Contains(k)).ToList())
            {
                _known.Remove(name);
                gone.Add("SD-" + name);
            }
        }
        foreach (var gone1 in gone) Gone?.Invoke(gone1);
        foreach (var c in changed) Found?.Invoke(c.Service!);
    }

    internal static SuperDropFoundService? Parse(string serviceName, string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            var txt = Convert.FromBase64String(root.GetProperty("txt").GetString()!);
            var port = root.GetProperty("port").GetInt32();
            var pid = root.TryGetProperty("pid", out var p) && p.TryGetInt32(out var pid0) ? pid0 : 0;
            if (pid > 0 && !Alive(pid)) return null; // a killed app leaves its file
            var endpoints = new List<SuperDropEndpoint>();
            if (root.TryGetProperty("roads", out var roads) && roads.ValueKind == JsonValueKind.Array)
                foreach (var road in roads.EnumerateArray())
                {
                    var kind = road.TryGetProperty("kind", out var k) && k.GetString() is { } token ? SuperDropRoads.FromToken(token) : null;
                    if (kind is { } roadKind && road.TryGetProperty("port", out var rp) && rp.TryGetInt32(out var roadPort) && roadPort is > 0 and <= 65535)
                        endpoints.Add(new SuperDropEndpoint(IPAddress.Loopback, roadPort, roadKind));
                }
            if (endpoints.Count == 0 && port is > 0 and <= 65535) endpoints.Add(new SuperDropEndpoint(IPAddress.Loopback, port, SuperDropRoadKind.Other));
            return new SuperDropFoundService(serviceName, txt, endpoints);
        }
        catch (Exception e) when (e is JsonException or FormatException or InvalidOperationException or KeyNotFoundException) { return null; }
    }

    private static bool Alive(int pid)
    {
        try { using var process = Process.GetProcessById(pid); return !process.HasExited; }
        catch (ArgumentException) { return false; }
        catch (InvalidOperationException) { return false; }
        catch (System.ComponentModel.Win32Exception) { return true; } // cannot be asked: assume it lives
    }

    private void SetStatus(Func<SuperDropTransportStatus, SuperDropTransportStatus> change)
    {
        SuperDropTransportStatus now;
        lock (_lock) { now = _status = change(_status); }
        StatusChanged?.Invoke(now);
    }

    public async ValueTask DisposeAsync()
    {
        lock (_lock) { if (_disposed) return; _disposed = true; }
        _timer?.Dispose();
        _watcher?.Dispose();
        await WithdrawAsync().ConfigureAwait(false);
    }
}

/// <summary>Under e2e with no shared folder: nothing is announced and nothing is looked for.</summary>
public sealed class SuperDropSilentTransport : ISuperDropTransport
{
    public event Action<SuperDropFoundService>? Found { add { } remove { } }
    public event Action<string>? Gone { add { } remove { } }
    public event Action<SuperDropTransportStatus>? StatusChanged;
    public SuperDropTransportStatus Status { get; private set; } = new(false, false);
    public void StartBrowsing() { Status = Status with { Browsing = true }; StatusChanged?.Invoke(Status); }
    public Task AnnounceAsync(SuperDropId id, byte[] txt, int port, CancellationToken cancel = default) => Task.CompletedTask;
    public Task WithdrawAsync(CancellationToken cancel = default) => Task.CompletedTask;
    public ValueTask DisposeAsync() => ValueTask.CompletedTask;
}

/// <summary>Small file helpers shared by the documents of Super Drop: readers never block a replacement, a replacement waits out a reader.</summary>
internal static class SuperDropFileIo
{
    /// <summary>Opens for reading in a way that lets another process rename over, or delete, the file at the same time.</summary>
    public static string ReadAllText(string path)
    {
        using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        using var reader = new StreamReader(stream, System.Text.Encoding.UTF8);
        return reader.ReadToEnd();
    }

    /// <summary>Moves <paramref name="temporary"/> over <paramref name="target"/> in one step; tries again for a moment when another process has the target open.</summary>
    public static void Replace(string temporary, string target)
    {
        for (var attempt = 0; ; attempt++)
        {
            try { File.Move(temporary, target, overwrite: true); return; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException && attempt < 40) { Thread.Sleep(10); }
        }
    }
}
