using System.Text.Json;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// NB13 / NB15 (e2e only): the ONE implementation of the Bluetooth stand-in's "air" — a folder in which every process that advertises keeps <c>adv-&lt;pid&gt;.json</c>
/// (its advertisement, its place in the room, a heartbeat) and every process that listens reads the others' files with a strength from the room (the path-loss model of
/// §20.5 run forwards plus a seeded noise of 2.5 dB). The format is the Mac's, so a Mac app and a Windows app can share one folder. Nothing here touches Bluetooth.
/// </summary>
public static class SuperDropStandInAir
{
    /// <summary>A beat older than this is a process that stopped advertising.</summary>
    public const double BeatSeconds = 4.0;

    public static string AdvertisementPath(string directory, int pid) => Path.Combine(directory, $"adv-{pid}.json");

    /// <summary>Write (or refresh the heartbeat of) this process's advertisement atomically.</summary>
    public static void Write(byte[] advertisement, double[]? at, string directory, int pid, DateTimeOffset now)
    {
        Directory.CreateDirectory(directory);
        var json = JsonSerializer.Serialize(new Dictionary<string, object>
        {
            ["adv"] = SuperDropRadioBytes.Hex(advertisement), ["at"] = at ?? [], ["t"] = now.ToUnixTimeMilliseconds() / 1000.0, ["pid"] = pid,
        });
        var path = AdvertisementPath(directory, pid);
        var temporary = path + ".tmp";
        File.WriteAllText(temporary, json);
        File.Move(temporary, path, true);
    }

    public static void Remove(string directory, int pid)
    {
        try { File.Delete(AdvertisementPath(directory, pid)); } catch (IOException) { } catch (UnauthorizedAccessException) { }
    }

    public readonly record struct Speaker(byte[] Bytes, int Pid, double[] At);

    /// <summary>Every advertisement in the air whose heartbeat is fresh.</summary>
    public static IReadOnlyList<Speaker> Live(string directory, DateTimeOffset now)
    {
        if (!Directory.Exists(directory)) return [];
        var found = new List<Speaker>();
        foreach (var file in Directory.EnumerateFiles(directory, "adv-*.json").OrderBy(f => f, StringComparer.Ordinal))
        {
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllBytes(file));
                var o = doc.RootElement;
                if (!o.TryGetProperty("adv", out var adv) || SuperDropRadioBytes.FromHex(adv.GetString()) is not { } bytes || !SuperDropSignal.IsSignal(bytes)) continue;
                if (!o.TryGetProperty("at", out var at) || at.ValueKind != JsonValueKind.Array || at.GetArrayLength() != 2) continue;
                if (!o.TryGetProperty("t", out var t) || !o.TryGetProperty("pid", out var pid)) continue;
                if (now.ToUnixTimeMilliseconds() / 1000.0 - t.GetDouble() >= BeatSeconds) continue;
                found.Add(new Speaker(bytes, pid.GetInt32(), [at[0].GetDouble(), at[1].GetDouble()]));
            }
            catch (Exception e) when (e is JsonException or IOException or InvalidOperationException or FormatException or UnauthorizedAccessException) { }
        }
        return found;
    }

    public readonly record struct Heard(byte[] Bytes, int Rssi);

    /// <summary>
    /// Everything the listener at <paramref name="mine"/> hears right now: the advertisement bytes and the strength, in file-name order, never its own, never a stale beat.
    /// <paramref name="range"/> (metres) is who hears whom; null = everybody hears everybody.
    /// </summary>
    public static IReadOnlyList<Heard> HeardBy(string directory, int listener, double[] mine, ulong step, DateTimeOffset now, double? range = null)
    {
        if (mine.Length != 2) return [];
        var heard = new List<Heard>();
        foreach (var air in Live(directory, now))
        {
            if (air.Pid == listener) continue;
            var d = Math.Max(0.1, Math.Sqrt(Math.Pow(mine[0] - air.At[0], 2) + Math.Pow(mine[1] - air.At[1], 2)));
            if (!IsInRange(d, range)) continue;
            var rssi = SuperDropRanging.P1m - 10 * SuperDropRanging.Exponent * Math.Log10(d) + Noise(listener, air.Pid, step) * 2.5;
            heard.Add(new Heard(air.Bytes, (int)Math.Round(rssi, MidpointRounding.AwayFromZero)));
        }
        return heard;
    }

    public static bool IsInRange(double distance, double? range) => range is not { } r || distance <= r;

    /// <summary>True when the places a and b are in range of each other (a missing place is in range of nothing under a range, of everything without one).</summary>
    public static bool InRange(double[]? a, double[]? b, double? range)
    {
        if (range is not { } r) return true;
        if (a is not { Length: 2 } || b is not { Length: 2 }) return false;
        return IsInRange(Math.Sqrt(Math.Pow(a[0] - b[0], 2) + Math.Pow(a[1] - b[1], 2)), r);
    }

    private static ulong Mix(ulong value)
    {
        unchecked
        {
            var z = value + 0x9E3779B97F4A7C15UL;
            z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL;
            z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL;
            return z ^ (z >> 31);
        }
    }

    /// <summary>A seeded, roughly normal number (the sum of four uniforms, scaled to a standard deviation of 1), each through SplitMix64's finalizer.</summary>
    public static double Noise(int listener, int speaker, ulong step)
    {
        unchecked
        {
            var key = Mix((ulong)(uint)listener * 0x100000001B3UL ^ Mix((ulong)(uint)speaker));
            var sum = 0.0;
            for (var k = 0; k < 4; k++) sum += (double)(Mix(key + step * 4 + (ulong)k) >> 11) / (double)(1UL << 53);
            return (sum - 2) / Math.Sqrt(4.0 / 12.0);
        }
    }
}

/// <summary>
/// The Bluetooth and Wi-Fi variables of the e2e seam (rule book / CLAUDE.md table). <b>Honoured only with <c>SE_E2E=1</c></b>; without it every value is null, so a stray
/// variable on a real PC changes nothing. Read here rather than in the shared environment file.
/// </summary>
public sealed record SuperDropRadioEnvironment(
    string? BluetoothDirectory, double[]? BluetoothAt, string BluetoothState, double? BluetoothRange, string? WifiDirectory, SuperDropBackgroundWatch.DutyCycle Duty, TimeSpan ShareHandshake)
{
    public static SuperDropRadioEnvironment Read(Func<string, string?> get)
    {
        var e2e = get("SE_E2E") == "1";
        string? Seam(string name) => e2e ? get(name) : null;
        double[]? at = null;
        if (Seam("SE_SUPERDROP_BLUETOOTH_AT") is { } text)
        {
            var parts = text.Split(',', StringSplitOptions.TrimEntries);
            if (parts.Length == 2 && double.TryParse(parts[0], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var x)
                && double.TryParse(parts[1], System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var y) && double.IsFinite(x) && double.IsFinite(y)) at = [x, y];
        }
        var state = Seam("SE_SUPERDROP_BLUETOOTH_STATE") is { } s && s is "poweredOff" or "unauthorized" or "unsupported" or "listenOnly" ? s : "poweredOn";
        double? range = Seam("SE_SUPERDROP_BLUETOOTH_RANGE") is { } r && double.TryParse(r, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var metres) && metres >= 0 ? metres : null;
        var handshake = Seam("SE_SUPERDROP_SHARE_HANDSHAKE_MS") is { } h && double.TryParse(h, out var ms) && ms > 0 ? TimeSpan.FromMilliseconds(ms) : TimeSpan.FromSeconds(10);
        return new SuperDropRadioEnvironment(
            Seam("SE_SUPERDROP_BLUETOOTH_DIR"), at, state, range, Seam("SE_SUPERDROP_WIFI_DIR"), SuperDropBackgroundWatch.DutyCycle.FromSeam(Seam("SE_SUPERDROP_BT_DUTY_MS")), handshake);
    }
}
