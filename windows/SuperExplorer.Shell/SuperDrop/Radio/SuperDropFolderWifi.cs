using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop.Radio;

/// <summary>
/// The stand-in Wi-Fi of the e2e seam (the Mac's format): <c>SE_SUPERDROP_WIFI_DIR/networks/&lt;ssid&gt;.json</c> = <c>{ssid, security (a CWSecurity raw value), password, netDir, networkID}</c>.
/// This computer's own state is <c>&lt;userData&gt;/superdrop/e2e-wifi.json</c> = <c>{ssid, security, location: allowed|denied|notDetermined, locationAnswer, scanNeedsLocation}</c>.
/// A join looks the name up, checks the password and "moves" this computer to that network by writing <c>e2e-network-id</c> and telling <see cref="OnNetworkMoved"/>.
/// Nothing real is touched. <b>The password is only compared, never stored or written.</b>
/// </summary>
public sealed class SuperDropFolderWifi : ISuperDropWifiPlatform
{
    public string Name => "stand-in";
    private readonly string _userData;
    private readonly string? _wifiDirectory;
    private readonly object _gate = new();

    /// <summary>Told with the network's folder (<c>netDir</c>) when a join moved this computer: the directory transport follows it.</summary>
    public Action<string>? OnNetworkMoved { get; set; }
    /// <summary>What the stand-in did, for the test state. Never a password.</summary>
    public int JoinRequests { get; private set; }
    public List<string> Joined { get; } = [];
    public List<string> Failures { get; } = [];
    public int LocationAsks { get; private set; }

    public SuperDropFolderWifi(string userData, string? wifiDirectory)
    {
        _userData = userData;
        _wifiDirectory = wifiDirectory;
    }

    private string StateFile => Path.Combine(_userData, "superdrop", "e2e-wifi.json");

    private Dictionary<string, JsonElement> Read()
    {
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllBytes(StateFile));
            return doc.RootElement.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.Clone());
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return []; }
    }

    private void Write(Dictionary<string, object?> json)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(StateFile)!);
        File.WriteAllText(StateFile + ".tmp", JsonSerializer.Serialize(json));
        File.Move(StateFile + ".tmp", StateFile, true);
    }

    private static string? Str(Dictionary<string, JsonElement> d, string key) => d.TryGetValue(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    public SuperDropLocationState LocationState => Str(Read(), "location") switch
    {
        "denied" => SuperDropLocationState.Denied, "notDetermined" => SuperDropLocationState.NotDetermined, _ => SuperDropLocationState.Allowed,
    };

    public Task<SuperDropLocationState> RequestLocationAsync()
    {
        lock (_gate)
        {
            LocationAsks++;
            var json = Read();
            if (LocationState == SuperDropLocationState.NotDetermined)
            {
                var answer = Str(json, "locationAnswer") ?? "allowed";
                var copy = json.ToDictionary(p => p.Key, p => (object?)p.Value);
                copy["location"] = answer;
                Write(copy);
            }
        }
        return Task.FromResult(LocationState);
    }

    private sealed record Network(string Ssid, long Security, string Password, string? NetDir, string? NetworkId);

    private Network? NetworkNamed(string ssid)
    {
        if (_wifiDirectory is null || ssid.Length == 0 || ssid.Any(c => c is '/' or '\\' or ':' || char.IsControl(c))) return null;
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(_wifiDirectory, "networks", ssid + ".json")));
            var o = doc.RootElement;
            return new Network(
                o.TryGetProperty("ssid", out var s) ? s.GetString() ?? ssid : ssid, o.TryGetProperty("security", out var sec) ? sec.GetInt64() : 4,
                o.TryGetProperty("password", out var p) ? p.GetString() ?? "" : "", o.TryGetProperty("netDir", out var n) ? n.GetString() : null,
                o.TryGetProperty("networkID", out var id) ? id.GetString() : null);
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException or InvalidOperationException) { return null; }
    }

    public SuperDropCurrentWifi? Current()
    {
        var json = Read();
        if (Str(json, "ssid") is not { } ssid) return null;
        var security = json.TryGetValue("security", out var s) && s.ValueKind == JsonValueKind.Number ? s.GetInt64() : NetworkNamed(ssid)?.Security ?? 4;
        return new SuperDropCurrentWifi(LocationState == SuperDropLocationState.Allowed ? ssid : null, SuperDropWifiKinds.ClassifyCwSecurity(security));
    }

    public async Task<SuperDropWifiJoinFailure?> JoinAsync(string ssid, SuperDropWifiSecurity security, SuperDropWifiSecret password)
    {
        lock (_gate) JoinRequests++;
        await Task.Delay(300);
        var json = Read();
        // scanNeedsLocation stands for a Windows that does not let an app without Location look for a network by name (a hand check on the real one)
        if (json.TryGetValue("scanNeedsLocation", out var needs) && needs.ValueKind == JsonValueKind.True && LocationState != SuperDropLocationState.Allowed)
        {
            lock (_gate) Failures.Add("notFound");
            return SuperDropWifiJoinFailure.NotFound;
        }
        if (NetworkNamed(ssid) is not { } target)
        {
            lock (_gate) Failures.Add("notFound");
            return SuperDropWifiJoinFailure.NotFound;
        }
        if (SuperDropWifiKinds.ClassifyCwSecurity(target.Security) == SuperDropWifiKind.Personal)
        {
            var ok = password.WithText(given => given == target.Password);
            if (!ok)
            {
                lock (_gate) Failures.Add("wrongPassword");
                return SuperDropWifiJoinFailure.WrongPassword;
            }
        }
        var state = json.ToDictionary(p => p.Key, p => (object?)p.Value);
        state["ssid"] = target.Ssid;
        state["security"] = target.Security;
        Write(state);
        if (target.NetworkId is { } networkId)
        {
            Directory.CreateDirectory(Path.Combine(_userData, "superdrop"));
            File.WriteAllText(Path.Combine(_userData, "superdrop", "e2e-network-id"), networkId);
        }
        if (target.NetDir is { } dir) OnNetworkMoved?.Invoke(dir);
        lock (_gate) Joined.Add(target.Ssid);
        return null;
    }
}

/// <summary>
/// The stand-in for "Remember in Credential Manager" under e2e: it keeps the NAMES in memory (and in <c>&lt;userData&gt;/superdrop/e2e-wifi-keychain.json</c> so a test can read them) and
/// <b>never a password</b> (a deviation from the Mac's stand-in, which wrote the password to a test-only file: nothing here writes it anywhere).
/// </summary>
public sealed class SuperDropFakeWifiRemember : ISuperDropWifiRemember
{
    public string Name => "fake";
    public bool Available { get; }
    public int Saves { get; private set; }
    private readonly string _file;
    private readonly SortedSet<string> _names = new(StringComparer.Ordinal);

    public SuperDropFakeWifiRemember(string userData, bool available = true)
    {
        Available = available;
        _file = Path.Combine(userData, "superdrop", "e2e-wifi-keychain.json");
    }

    public bool Save(string ssid, SuperDropWifiSecret password)
    {
        if (!Available || ssid.Length == 0) return false;
        _names.Add(ssid);
        Saves++;
        Persist();
        return true;
    }

    public bool Forget(string ssid)
    {
        var removed = _names.Remove(ssid);
        Persist();
        return removed;
    }

    public IReadOnlyList<string> Names() => _names.ToList();

    private void Persist()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(_file)!);
        File.WriteAllText(_file, JsonSerializer.Serialize(new { names = _names.ToList(), saves = Saves }));
    }
}
