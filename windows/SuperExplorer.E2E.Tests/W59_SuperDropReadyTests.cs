using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_59 · the map is ready before I open it. The real exe as the app and as the tray helper over a shared folder (the "network") and a shared folder that stands in for the
/// air (Bluetooth). Nothing real is touched: no radio, no Run key, no notification.
/// </summary>
public class W59_SuperDropReadyTests
{
    private sealed class Kit : IAsyncDisposable
    {
        private readonly List<Fixture> fixtures = [];
        public Fixture Network { get; } = SuperDropFixtures.Network();
        public Fixture Files { get; } = Fixture.Make();
        public Fixture Air { get; } = Fixture.Make(prefix: "se-air");
        public string HelperPipe { get; } = SuperDropHelperApp.NewPipeName();
        public Kit() => fixtures.AddRange([Network, Files, Air]);

        public (Fixture UserData, Fixture Home) Folders()
        {
            var data = Fixture.Make(prefix: "se-userdata");
            var home = Fixture.MakeHome();
            Directory.CreateDirectory(Path.Combine(home.Path, "Downloads"));
            fixtures.AddRange([data, home]);
            return (data, home);
        }

        public Dictionary<string, string> Env(string name, string? at = "0,0") => new(Computer(Network, Files, name).Env!)
        {
            ["SE_SUPERDROP_BLUETOOTH_DIR"] = Air.Path, ["SE_SUPERDROP_BLUETOOTH_AT"] = at ?? "0,0", ["SE_SUPERDROP_BT_DUTY_MS"] = "300:1000", ["SE_SUPERDROP_HELPER_PIPE"] = HelperPipe,
        };

        public Task<SuperExplorerApp> App(string name, Fixture data, Fixture home) => SuperExplorerApp.LaunchAsync(Files.Path, home.Path, data.Path, env: Env(name));

        public async ValueTask DisposeAsync()
        {
            try { await using var left = await SuperDropHelperApp.AttachAsync(HelperPipe, TimeSpan.FromMilliseconds(600)); }
            catch (E2EException) { }
            foreach (var fixture in fixtures) fixture.Delete();
        }
    }

    private static string Window(Fixture data) => Path.Combine(data.Path, "superdrop", "signal-window.json");
    private static string Cache(Fixture data) => Path.Combine(data.Path, "superdrop", "helper-cache.json");
    private static void SetBluetooth(Fixture data, bool on)
    {
        Directory.CreateDirectory(Path.Combine(data.Path, "settings"));
        File.WriteAllText(Path.Combine(data.Path, "settings", "superdrop-bluetooth.json"), $"{{\"enabled\":{(on ? "true" : "false")}}}");
    }
    private static void WriteKeys(Fixture data, byte[] own, params (string Id, byte[] Key)[] held)
    {
        Directory.CreateDirectory(Path.Combine(data.Path, "superdrop"));
        var items = string.Join(",", held.Select(h => $"\"{h.Id}\":\"{Convert.ToHexString(h.Key).ToLowerInvariant()}\""));
        File.WriteAllText(Path.Combine(data.Path, "superdrop", "signal.json"), $"{{\"own\":\"{Convert.ToHexString(own).ToLowerInvariant()}\",\"held\":{{{items}}}}}");
    }
    private static async Task WaitFor(string what, Func<bool> condition, int seconds = 10)
    {
        var clock = Stopwatch.StartNew();
        while (!condition()) { if (clock.Elapsed.TotalSeconds > seconds) throw new E2EException("Timed out waiting for: " + what); await Task.Delay(50); }
    }
    private static byte[] Advertisement(byte[] key)
    {
        var epoch = (ulong)Math.Floor(DateTimeOffset.UtcNow.ToUnixTimeSeconds() / 900.0);
        var message = System.Text.Encoding.ASCII.GetBytes("sd-ble-1").Concat(BitConverter.GetBytes(epoch).Reverse()).ToArray();
        return new byte[] { 0x53, 0x44, 0x42, 0x31 }.Concat(HMACSHA256.HashData(key, message).Take(12)).ToArray();
    }

    // ---- the window exists only while BOTH switches are on

    [Fact]
    public async Task TheSignalWindowExistsOnlyWhileBothSwitchesAreOnAndGoesWithinASecondWhenEitherGoesOff()
    {
        await using var kit = new Kit();
        var (data, home) = kit.Folders();
        var own = RandomNumberGenerator.GetBytes(32);
        WriteKeys(data, own);
        SetBluetooth(data, true); // the near lane's switch is on, the background switch is not
        await using var app = await kit.App("Anna-PC", data, home);
        await app.OpenMap();
        Assert.False(File.Exists(Window(data)));
        Assert.False((await app.Drop()).GetProperty("background").GetProperty("ready").GetProperty("wanted").GetBoolean());

        Assert.True(await app.CommandAsync("superdrop.background.on"));
        await WaitFor("the window is written", () => File.Exists(Window(data)));
        var written = (await app.Drop()).GetProperty("background").GetProperty("ready");
        Assert.True(written.GetProperty("windowWrites").GetInt32() >= 1);
        // it holds tokens, not keys
        var text = File.ReadAllText(Window(data));
        Assert.DoesNotContain(Convert.ToHexString(own).ToLowerInvariant(), text);

        SetBluetooth(data, false); // the Bluetooth switch goes off: gone within a second
        var clock = Stopwatch.StartNew();
        await WaitFor("the window is deleted", () => !File.Exists(Window(data)), 5);
        Assert.True(clock.Elapsed.TotalSeconds < 2.0, $"the window went in {clock.Elapsed.TotalSeconds:0.0} s");

        SetBluetooth(data, true);
        await WaitFor("the window is back", () => File.Exists(Window(data)));
        Assert.True(await app.CommandAsync("superdrop.background.off")); // the other switch
        clock.Restart();
        await WaitFor("the window is deleted again", () => !File.Exists(Window(data)), 5);
        Assert.True(clock.Elapsed.TotalSeconds < 2.0);
    }

    // ---- the helper: bursts, the cache, the drawing

    [Fact]
    public async Task TheHelperListensInBurstsResolvesATrustedComputerKeepsACacheAndTheAppDrawsItAtOnce()
    {
        await using var kit = new Kit();
        var (dataA, homeA) = kit.Folders();
        var (dataB, homeB) = kit.Folders();
        var bobId = await SuperDropTrusted.MakeIdentity(kit.Network, kit.Files, "Bob-PC", dataB.Path);
        var own = RandomNumberGenerator.GetBytes(32);
        var bobKey = RandomNumberGenerator.GetBytes(32);
        var annaId = await SuperDropTrusted.MakeIdentity(kit.Network, kit.Files, "Anna-PC", dataA.Path);
        SuperDropTrusted.Trust(dataA.Path, (bobId, "Bob-PC"));
        WriteKeys(dataA, own, (bobId, bobKey));
        SetBluetooth(dataA, true);

        // Anna sees Bob once on the network, so she knows what kind of computer he is; the switch goes on
        {
            await using var bob = await kit.App("Bob-PC", dataB, homeB);
            await bob.OpenMap();
            var app = await kit.App("Anna-PC", dataA, homeA);
            try
            {
                await app.OpenMap();
                await app.SeesExactly("Bob-PC");
                Assert.True(await app.CommandAsync("superdrop.background.on"));
                await WaitFor("the window has Bob's row", () => File.Exists(Window(dataA)));
                Assert.Equal(2, (await app.Drop()).GetProperty("background").GetProperty("ready").GetProperty("windowRows").GetInt32());
            }
            finally { await app.QuitAsync(); }
        } // Bob is gone from the network now

        // nothing of the radio was made before the helper had both switches on
        await using var helper = await SuperDropHelperApp.AttachAsync(kit.HelperPipe);
        var started = await helper.WaitUntilAsync("the watch uses the radio", s => s.GetProperty("watch").GetProperty("radio").ValueKind == JsonValueKind.String);
        Assert.Equal("SuperDropFolderRadio", started.GetProperty("watch").GetProperty("radio").GetString());
        Assert.Equal("usable", started.GetProperty("watch").GetProperty("window").GetString());

        // Bob is in the air, 2 metres away; strangers too
        var speaking = new CancellationTokenSource();
        var air = Task.Run(async () =>
        {
            var bobAdv = Advertisement(bobKey);
            var strangerAdv = Advertisement(RandomNumberGenerator.GetBytes(32));
            while (!speaking.IsCancellationRequested)
            {
                WriteAir(kit.Air.Path, 700001, bobAdv, [1.5, 0]);
                WriteAir(kit.Air.Path, 700002, strangerAdv, [2, 1]);
                try { await Task.Delay(500, speaking.Token); } catch (OperationCanceledException) { }
            }
        });
        try
        {
            var seen = await helper.WaitUntilAsync("Bob is resolved and cached", s =>
                s.GetProperty("watch").GetProperty("cacheEntries").EnumerateArray().Any(e => e.GetProperty("id").GetString() == bobId), TimeSpan.FromSeconds(20));
            seen = await helper.WaitUntilAsync("a second burst and a stranger heard", s => s.GetProperty("watch").GetProperty("bursts").GetInt32() >= 2 && s.GetProperty("watch").GetProperty("strangers").GetInt32() >= 1, TimeSpan.FromSeconds(10));
            var watch = seen.GetProperty("watch");
            Assert.True(watch.GetProperty("bursts").GetInt32() >= 2, "the helper listens in bursts");
            Assert.True(watch.GetProperty("strangers").GetInt32() >= 1, "a stranger is counted, never kept: " + watch);
            Assert.DoesNotContain(watch.GetProperty("cacheEntries").EnumerateArray(), e => e.GetProperty("id").GetString() != bobId);
            Assert.NotEqual(JsonValueKind.Null, watch.GetProperty("advertised").ValueKind);
            await WaitFor("the cache is written", () => File.Exists(Cache(dataA)));

            // a sleeping PC has no radio
            await helper.SendAsync("sleep", new Dictionary<string, object?> { ["asleep"] = true });
            await helper.WaitUntilAsync("no radio asleep", s => s.GetProperty("watch").GetProperty("radio").ValueKind == JsonValueKind.Null);
            await helper.SendAsync("sleep", new Dictionary<string, object?> { ["asleep"] = false });
            await helper.WaitUntilAsync("the radio is back", s => s.GetProperty("watch").GetProperty("radio").ValueKind == JsonValueKind.String);
        }
        finally { speaking.Cancel(); await air; }

        // the app opens: Bob is drawn from the cache at once, before any discovery has spoken (he is not on the network)
        var again = await kit.App("Anna-PC", dataA, homeA);
        try
        {
            await again.OpenMap();
            var ready = (await again.Drop()).GetProperty("background").GetProperty("ready");
            Assert.True(ready.GetProperty("cachedDrawn").GetInt32() >= 1);
            Assert.Contains(bobId, ready.GetProperty("cachedLive").EnumerateArray().Select(x => x.GetString()).Concat((await again.Drop()).GetProperty("peers").EnumerateArray().Select(p => p.GetProperty("id").GetString())));
            Assert.NotNull((await again.Drop()).Peer("Bob-PC"));
            app_Screenshot(again);

            // a send to a computer that is only drawn waits up to 8 s for a live endpoint, then says so
            await again.ClickAsync("superdrop.peer:" + bobId);
            File.WriteAllText(Path.Combine(again.UserData, "e2e-superdrop-pick.json"), JsonSerializer.Serialize(new { paths = new[] { Path.Combine(kit.Files.Path, "x.txt") } }));
            File.WriteAllText(Path.Combine(kit.Files.Path, "x.txt"), "x");
            var clock = Stopwatch.StartNew();
            await again.CommandAsync("superdrop.send-files");
            try { await again.WaitUntilStateAsync("the send gave up", s => s.Feature("superdrop").TryGetProperty("outgoing", out var o) && o.ValueKind == JsonValueKind.Array
                && o.EnumerateArray().Any(t => t.TryGetProperty("state", out var st) && st.GetString() is "failed" or "noanswer" or "declined" or "cancelled" or "paused" or "nocontact"), TimeSpan.FromSeconds(25));
            }
            catch (E2EException e)
            {
                var d = await again.Drop();
                throw new E2EException(e.Message + "\noutgoing: " + (d.TryGetProperty("outgoing", out var o) ? o.ToString() : "none") + "\npeers: " + d.GetProperty("peers"));
            }
            Assert.True(clock.Elapsed.TotalSeconds >= 6.5, $"the send waited {clock.Elapsed.TotalSeconds:0.0} s for a live endpoint");
        }
        finally { await again.QuitAsync(); }
        _ = annaId;
    }

    private static void app_Screenshot(SuperExplorerApp app) { try { app.Screenshot("w_59-cached-computer"); } catch (E2EException) { } }

    private static void WriteAir(string dir, int pid, byte[] adv, double[] at)
    {
        var json = JsonSerializer.Serialize(new Dictionary<string, object> { ["adv"] = Convert.ToHexString(adv).ToLowerInvariant(), ["at"] = at, ["t"] = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0, ["pid"] = pid });
        var path = Path.Combine(dir, $"adv-{pid}.json");
        File.WriteAllText(path + ".tmp", json);
        File.Move(path + ".tmp", path, true);
    }

    // ---- both switches off: everything is deleted and the helper's radio is gone

    [Fact]
    public async Task TurningTheBluetoothSwitchOffDeletesTheWindowAndTheCacheAndTheHelpersRadioStops()
    {
        await using var kit = new Kit();
        var (data, home) = kit.Folders();
        WriteKeys(data, RandomNumberGenerator.GetBytes(32));
        SetBluetooth(data, true);
        var app = await kit.App("Anna-PC", data, home);
        try { await app.OpenMap(); Assert.True(await app.CommandAsync("superdrop.background.on")); await WaitFor("window", () => File.Exists(Window(data))); }
        finally { await app.QuitAsync(); }
        await using var helper = await SuperDropHelperApp.AttachAsync(kit.HelperPipe);
        await helper.WaitUntilAsync("radio", s => s.GetProperty("watch").GetProperty("radio").ValueKind == JsonValueKind.String);
        await WaitFor("cache", () => File.Exists(Cache(data)), 15);

        SetBluetooth(data, false);
        var clock = Stopwatch.StartNew();
        await helper.WaitUntilAsync("the radio is gone", s => s.GetProperty("watch").GetProperty("running").ValueKind == JsonValueKind.False || s.GetProperty("watch").GetProperty("radio").ValueKind == JsonValueKind.Null, TimeSpan.FromSeconds(3));
        await WaitFor("the cache is deleted", () => !File.Exists(Cache(data)), 3);
        await WaitFor("the window is deleted", () => !File.Exists(Window(data)), 3);
        Assert.True(clock.Elapsed.TotalSeconds < 3);
    }
}
