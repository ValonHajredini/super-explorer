using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop.Radio;

/// <summary>
/// Under <c>SE_E2E=1</c>: a radio that touches no Bluetooth. With <c>SE_SUPERDROP_BLUETOOTH_DIR</c> the folder is the air (Core's <see cref="SuperDropStandInAir"/>, the Mac's
/// file format): each app writes <c>adv-&lt;pid&gt;.json</c> and "hears" every other app's file with a strength from the room. Without the folder it hears nothing.
/// It counts the two objects the real radio would make, so "no object until turned on" is provable.
/// </summary>
public sealed class SuperDropFolderRadio : ISuperDropLinkRadio, IDisposable
{
    public Action<byte[], int>? OnHeard { get; set; }
    public Action<SuperDropRadioState>? OnState { get; set; }
    public Action<ISuperDropRadioLink>? OnIncomingLink { get; set; }
    public SuperDropRadioState State { get; }
    /// <summary>Under <c>SE_SUPERDROP_BLUETOOTH_STATE=listenOnly</c>: an adapter that answers and listens but never starts advertising (this PC's was measured so).</summary>
    public bool AdvertisingFailed { get; }

    private readonly string? _directory;
    private readonly double[]? _at;
    private readonly double? _range;
    private readonly int _pid;
    private readonly Func<DateTimeOffset> _now;
    private readonly SuperDropRadioCounters _counters;
    private readonly object _gate = new();
    private byte[]? _advertisement;
    private bool _listening;
    private Timer? _timer;
    private ulong _step;
    private DateTimeOffset _lastWrite = DateTimeOffset.MinValue;

    public SuperDropFolderRadio(SuperDropRadioEnvironment environment, SuperDropRadioCounters counters, int? pid = null, Func<DateTimeOffset>? now = null, TimeSpan? poll = null)
    {
        _directory = environment.BluetoothDirectory;
        AdvertisingFailed = environment.BluetoothState == "listenOnly";
        _at = environment.BluetoothAt;
        _range = environment.BluetoothRange;
        State = environment.BluetoothState switch
        {
            "poweredOff" => SuperDropRadioState.Off, "unauthorized" => SuperDropRadioState.Unauthorized, "unsupported" => SuperDropRadioState.Unsupported, _ => SuperDropRadioState.Ready,
        };
        _pid = pid ?? Environment.ProcessId;
        _now = now ?? (() => DateTimeOffset.UtcNow);
        _counters = counters;
        counters.NoteObjectMade();
        counters.NoteObjectMade();
        if (_directory is not null) Directory.CreateDirectory(_directory);
        var every = poll ?? TimeSpan.FromMilliseconds(250);
        _timer = new Timer(_ => Poll(), null, every, every);
    }

    public void SetAdvertisement(byte[]? bytes)
    {
        if (AdvertisingFailed) return;
        lock (_gate)
        {
            _advertisement = bytes is null ? null : (byte[])bytes.Clone();
            WriteFile();
        }
        if (bytes is not null) _counters.NoteAdvertisementStarted();
    }

    public void SetListening(bool on)
    {
        lock (_gate)
        {
            if (on && !_listening) _counters.NoteScanStarted();
            _listening = on;
        }
    }

    public void Stop()
    {
        lock (_gate)
        {
            _timer?.Dispose();
            _timer = null;
            if (_directory is not null) SuperDropStandInAir.Remove(_directory, _pid);
            OnHeard = null;
            OnState = null;
            OnIncomingLink = null;
        }
    }

    public void Dispose() => Stop();

    private void WriteFile()
    {
        if (_directory is null) return;
        if (_advertisement is null) { SuperDropStandInAir.Remove(_directory, _pid); return; }
        SuperDropStandInAir.Write(_advertisement, _at, _directory, _pid, _now());
        _lastWrite = _now();
    }

    private void Poll()
    {
        try
        {
            Action<byte[], int>? heard;
            List<SuperDropStandInAir.Heard> hits = [];
            lock (_gate)
            {
                if (_timer is null || State != SuperDropRadioState.Ready) return;
                if (_advertisement is not null && (_now() - _lastWrite).TotalSeconds > 1) WriteFile();   // the heartbeat
                AcceptLinks();
                heard = OnHeard;
                if (_listening && _directory is not null && _at is { Length: 2 })
                {
                    _step++;
                    hits.AddRange(SuperDropStandInAir.HeardBy(_directory, _pid, _at, _step, _now(), _range));
                }
            }
            foreach (var hit in hits) heard?.Invoke(hit.Bytes, hit.Rssi);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { /* a shared folder can be busy; the next beat tries again */ }
    }

    // links: link-<id>.i2r / .r2i (append-only), .up, .closed-i / .closed-r, and a request connect-<pid of the answerer>-<id>.json

    public async Task<ISuperDropRadioLink?> ConnectAsync(Func<byte[], bool> matches, CancellationToken cancel = default)
    {
        if (State != SuperDropRadioState.Ready || _directory is null) return null;
        int? target = null;
        foreach (var air in SuperDropStandInAir.Live(_directory, _now()))
            if (air.Pid != _pid && SuperDropStandInAir.InRange(_at, air.At, _range) && matches(air.Bytes)) target = air.Pid;
        if (target is null) return null;
        var id = Guid.NewGuid().ToString("N")[..12];
        var link = new SuperDropFolderLink(_directory, id, initiating: true);
        try
        {
            var request = JsonSerializer.Serialize(new Dictionary<string, object> { ["from"] = _pid, ["at"] = _at ?? [] });
            var path = Path.Combine(_directory, $"connect-{target}-{id}.json");
            File.WriteAllText(path + ".tmp", request);
            File.Move(path + ".tmp", path, true);
        }
        catch (IOException) { link.Close(); return null; }
        var up = Path.Combine(_directory, $"link-{id}.up");
        for (var i = 0; i < 50; i++)
        {
            if (File.Exists(up)) return link;
            try { await Task.Delay(100, cancel); } catch (OperationCanceledException) { break; }
        }
        link.Close();
        return null;
    }

    private void AcceptLinks()
    {
        if (_directory is null || !Directory.Exists(_directory)) return;
        var prefix = $"connect-{_pid}-";
        foreach (var file in Directory.EnumerateFiles(_directory, prefix + "*.json").ToList())
        {
            var id = Path.GetFileNameWithoutExtension(file)[prefix.Length..];
            double[]? requester = null;
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllBytes(file));
                if (doc.RootElement.TryGetProperty("at", out var at) && at.ValueKind == JsonValueKind.Array && at.GetArrayLength() == 2) requester = [at[0].GetDouble(), at[1].GetDouble()];
            }
            catch (Exception e) when (e is JsonException or IOException) { }
            try { File.Delete(file); } catch (IOException) { }
            // a link only reaches a computer within the stand-in's range; and like the real service (§21.1) a computer that is not advertising answers no link
            if (!SuperDropStandInAir.InRange(requester, _at, _range) || _advertisement is null) continue;
            if (id.Length == 0 || !id.All(c => Uri.IsHexDigit(c) || c == '-')) continue;
            var link = new SuperDropFolderLink(_directory, id, initiating: false);
            File.WriteAllBytes(Path.Combine(_directory, $"link-{id}.up"), []);
            OnIncomingLink?.Invoke(link);
        }
    }
}

/// <summary>One end of a stand-in link: appends to its own file, reads the other's by offset every 0.1 s.</summary>
public sealed class SuperDropFolderLink : ISuperDropRadioLink
{
    public Action<byte[]>? OnData { get; set; }
    public Action? OnClosed { get; set; }
    private readonly string _directory, _id, _send, _receive, _mine, _theirs;
    private long _offset;
    private Timer? _timer;
    private bool _closed;
    private readonly object _gate = new();

    public SuperDropFolderLink(string directory, string id, bool initiating)
    {
        _directory = directory;
        _id = id;
        var i2r = Path.Combine(directory, $"link-{id}.i2r");
        var r2i = Path.Combine(directory, $"link-{id}.r2i");
        _send = initiating ? i2r : r2i;
        _receive = initiating ? r2i : i2r;
        _mine = Path.Combine(directory, $"link-{id}.closed-{(initiating ? "i" : "r")}");
        _theirs = Path.Combine(directory, $"link-{id}.closed-{(initiating ? "r" : "i")}");
        foreach (var p in new[] { i2r, r2i }) if (!File.Exists(p)) File.WriteAllBytes(p, []);
        _timer = new Timer(_ => Poll(), null, TimeSpan.FromMilliseconds(100), TimeSpan.FromMilliseconds(100));
    }

    public void Send(byte[] data)
    {
        lock (_gate)
        {
            if (_closed) return;
            try { using var stream = new FileStream(_send, FileMode.Append, FileAccess.Write, FileShare.ReadWrite); stream.Write(data); }
            catch (IOException) { }
        }
    }

    private void Poll()
    {
        byte[]? chunk = null;
        var theirsClosed = false;
        lock (_gate)
        {
            if (_closed) return;
            try
            {
                using var stream = new FileStream(_receive, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                stream.Seek(_offset, SeekOrigin.Begin);
                using var memory = new MemoryStream();
                stream.CopyTo(memory);
                if (memory.Length > 0) { chunk = memory.ToArray(); _offset += chunk.Length; }
            }
            catch (IOException) { }
            theirsClosed = File.Exists(_theirs);
        }
        if (chunk is not null) OnData?.Invoke(chunk);
        if (theirsClosed) Finish(notifyOther: false);
    }

    public void Close() => Finish(notifyOther: true);

    private void Finish(bool notifyOther)
    {
        Action? callback;
        lock (_gate)
        {
            if (_closed) return;
            _closed = true;
            _timer?.Dispose();
            _timer = null;
            try
            {
                if (notifyOther) File.WriteAllBytes(_mine, []);
                else foreach (var ext in new[] { "i2r", "r2i", "up", "closed-i", "closed-r" }) File.Delete(Path.Combine(_directory, $"link-{_id}.{ext}"));
            }
            catch (IOException) { }
            callback = OnClosed;
            OnClosed = null;
            OnData = null;
        }
        callback?.Invoke();
    }
}
