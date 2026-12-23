using System.Text.Json;
using SuperExplorer.E2EKit;
using static SuperExplorer.E2E.Tests.SuperDropFixtures;

namespace SuperExplorer.E2E.Tests;

/// <summary>What w_57, w_58 and w_60 share: computers in a room (the Bluetooth stand-in's folder, each at a place), that trust each other, with the Bluetooth switch on.</summary>
internal sealed class NearRoom : IDisposable
{
    public Fixture Network { get; } = Network();
    public Fixture Files { get; } = Fixture.Make();
    public Fixture Air { get; } = Fixture.Make(prefix: "se-superdrop-air");
    public Fixture Wifi { get; } = Fixture.Make(prefix: "se-superdrop-wifi");
    private readonly List<Fixture> data = [];
    private readonly List<Fixture> extra = [];

    public record Member(string Name, string UserData, string Id, double X, double Y, Fixture Net);

    /// <summary>Makes the computer's key (one launch) and returns where it lives.</summary>
    public async Task<Member> MakeAsync(string name, double x, double y, Fixture? net = null)
    {
        var folder = Fixture.Make(prefix: "se-userdata");
        data.Add(folder);
        var id = await SuperDropTrusted.MakeIdentity(net ?? Network, Files, name, folder.Path);
        return new Member(name, folder.Path, id, x, y, net ?? Network);
    }

    /// <summary>Everybody in <paramref name="members"/> trusts everybody else, and (optionally) has Bluetooth on, with arranging.</summary>
    public static void Prepare(IReadOnlyList<Member> members, bool bluetooth = true, bool arrange = true, bool trustAll = true)
    {
        foreach (var me in members)
        {
            if (trustAll) SuperDropTrusted.Trust(me.UserData, members.Where(m => m.Id != me.Id).Select(m => (m.Id, m.Name)).ToArray());
            if (!bluetooth) continue;
            var folder = Path.Combine(me.UserData, "settings");
            Directory.CreateDirectory(folder);
            File.WriteAllText(Path.Combine(folder, "superdrop-bluetooth.json"), $"{{\"enabled\":true,\"arrangeByDistance\":{(arrange ? "true" : "false")}}}");
        }
    }

    public AppLaunch Launch(Member m, string appearance = "light", IReadOnlyDictionary<string, string>? more = null, Fixture? net = null)
    {
        var env = new Dictionary<string, string>
        {
            ["SE_SUPERDROP_NETWORK_DIR"] = (net ?? m.Net).Path, ["SE_SUPERDROP_NAME"] = m.Name, ["SE_SUPERDROP_HARDWARE_ID"] = "hw-" + m.Name,
            ["SE_SUPERDROP_BLUETOOTH_DIR"] = Air.Path, ["SE_SUPERDROP_BLUETOOTH_AT"] = $"{m.X.ToString(System.Globalization.CultureInfo.InvariantCulture)},{m.Y.ToString(System.Globalization.CultureInfo.InvariantCulture)}",
            ["SE_SUPERDROP_WIFI_DIR"] = Wifi.Path,
        };
        foreach (var (k, v) in more ?? new Dictionary<string, string>()) env[k] = v;
        return new AppLaunch(Files.Path, UserData: m.UserData, Appearance: appearance, Env: env);
    }

    public Fixture Another(string prefix = "se-superdrop-net") { var f = Fixture.Make(prefix: prefix); extra.Add(f); return f; }

    public void Dispose()
    {
        Network.Dispose(); Files.Dispose(); Air.Dispose(); Wifi.Dispose();
        foreach (var f in data.Concat(extra)) f.Dispose();
    }
}

internal static class NearState
{
    /// <summary>A taller window, so a picture shows the whole map.</summary>
    public static async Task TallAsync(this SuperExplorerApp app, int height = 1000) { await app.SendAsync("superdrop.e2e-resize", new Dictionary<string, object?> { ["height"] = height }); await Task.Delay(600); }

    public static JsonElement Bt(this JsonElement drop) => drop.GetProperty("bluetooth");
    public static JsonElement Share(this JsonElement drop) => drop.GetProperty("shareWifi");
    public static JsonElement PassOn(this JsonElement drop) => drop.GetProperty("passOn");

    public static Task<AppState> WaitBtAsync(this SuperExplorerApp app, string what, Func<JsonElement, bool> test) =>
        app.WaitUntilStateAsync(what, s => s.Feature("superdrop").TryGetProperty("bluetooth", out var bt) && test(bt));

    /// <summary>How many Bluetooth samples this PC has taken of <paramref name="id"/> so far: "a while" is judged in samples, never in seconds (a busy machine samples slower).</summary>
    public static int Samples(this JsonElement bt, string id) => bt.GetProperty("ranges").TryGetProperty(id, out var r) ? r.GetProperty("samples").GetInt32() : 0;

    /// <summary>Waits until <paramref name="id"/> was sampled <paramref name="more"/> more times (the ceiling is only there so a dead radio fails the test).</summary>
    public static async Task<AppState> SampledAsync(this SuperExplorerApp app, string id, int more)
    {
        var start = (await app.Drop()).Bt().Samples(id);
        return await app.WaitUntilStateAsync($"{more} more samples of {id[..4]}", s => s.Feature("superdrop").Bt().Samples(id) >= start + more, TimeSpan.FromSeconds(90));
    }

    public static double? Metres(this JsonElement bt, string id)
    {
        foreach (var k in bt.GetProperty("known").EnumerateArray()) if (k.GetProperty("id").GetString() == id) return k.GetProperty("metres").GetDouble();
        return null;
    }

    /// <summary>How far the node is from this PC's disc on the map (points).</summary>
    public static double? FromCentre(this JsonElement drop, string name)
    {
        var at = drop.Peer(name)?.GetProperty("at");
        if (at is not { ValueKind: JsonValueKind.Object } o) return null;
        var (x, y) = (o.GetProperty("x").GetDouble(), o.GetProperty("y").GetDouble());
        return Math.Sqrt(x * x + y * y);
    }
}

/// <summary>Anna and Bob trust each other, swap keys on one network, and then Bob goes to another one: Anna sees him dotted, "On another network" (§21.2).</summary>
internal sealed class ShareRoom : IAsyncDisposable
{
    public const string Password = "swordfish42";
    public NearRoom Room { get; } = new();
    public SuperExplorerApp A = null!, B = null!;
    public NearRoom.Member Anna = null!, Bob = null!;
    public Fixture Other = null!;

    public static async Task<ShareRoom> StartAsync(string anna = "Anna-PC", string bob = "Bob-PC", int security = 4, string? bobWifi = null, string appearance = "light",
        IReadOnlyDictionary<string, string>? annaEnv = null, IReadOnlyDictionary<string, string>? bobEnv = null, string? ssid = "Cafe")
    {
        var s = new ShareRoom();
        var room = s.Room;
        s.Anna = await room.MakeAsync(anna, 0, 0);
        s.Bob = await room.MakeAsync(bob, 2, 0);
        NearRoom.Prepare([s.Anna, s.Bob]);
        s.Other = room.Another();
        // this PC's own Wi-Fi, and the networks in the air
        Directory.CreateDirectory(Path.Combine(room.Wifi.Path, "networks"));
        if (ssid is not null)
        {
            File.WriteAllText(Path.Combine(room.Wifi.Path, "networks", ssid + ".json"),
                $"{{\"ssid\":\"{ssid}\",\"security\":{security},\"password\":\"{Password}\",\"netDir\":{System.Text.Json.JsonSerializer.Serialize(room.Network.Path)},\"networkID\":\"cafe\"}}");
            Directory.CreateDirectory(Path.Combine(s.Anna.UserData, "superdrop"));
            File.WriteAllText(Path.Combine(s.Anna.UserData, "superdrop", "e2e-wifi.json"), $"{{\"ssid\":\"{ssid}\",\"security\":{security},\"location\":\"allowed\"}}");
        }
        if (bobWifi is not null)
        {
            Directory.CreateDirectory(Path.Combine(s.Bob.UserData, "superdrop"));
            File.WriteAllText(Path.Combine(s.Bob.UserData, "superdrop", "e2e-wifi.json"), bobWifi);
        }
        s.A = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: s.Anna.UserData, appearance: appearance, env: room.Launch(s.Anna, appearance, annaEnv).Env);
        var b1 = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: s.Bob.UserData, env: room.Launch(s.Bob).Env);
        await s.A.OpenMap();
        await b1.OpenMap();
        await s.A.SeesExactly(bob);
        await s.A.WaitBtAsync("Bob's key is held", bt => bt.GetProperty("held").EnumerateArray().Any(x => x.GetString() == s.Bob.Id));
        await b1.WaitBtAsync("Anna's key is held", bt => bt.GetProperty("held").EnumerateArray().Any(x => x.GetString() == s.Anna.Id));
        await b1.QuitAsync();
        s.B = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: s.Bob.UserData, env: room.Launch(s.Bob, "light", bobEnv, s.Other).Env);
        await s.B.OpenMap();
        await s.A.WaitUntilStateAsync("Bob is dotted", st => st.Feature("superdrop").Peer(bob) is { } p && p.GetProperty("anotherNetwork").GetBoolean());
        await s.A.TallAsync();   // the dotted node and its button lie low on the map: a taller window keeps them in the picture and under the pointer
        await s.B.TallAsync();
        return s;
    }

    public async Task ShareAsync(string ssid = "Cafe", string? password = Password, bool portal = false, bool remember = false)
    {
        await A.ClickAsync("superdrop.peer:" + Bob.Id);
        await A.ClickAsync("superdrop.share-wifi:" + Bob.Id);
        await A.WaitForElementAsync("superdrop.share.sheet.ssid");
        if (password is not null)
        {
            await A.ClickAsync("superdrop.share.sheet.password");
            await A.TypeAsync(password);
        }
        if (portal) await A.ClickAsync("superdrop.share.sheet.portal");
        if (remember) await A.ClickAsync("superdrop.share.sheet.remember");
        await A.ClickAsync("superdrop.share.sheet.share");
    }

    public static JsonElement Last(JsonElement drop) => drop.Share().GetProperty("sessions").EnumerateArray().Last();

    public async Task BothSeeTheCodeAsync()
    {
        await A.WaitUntilStateAsync("Anna sees a code", st => st.Feature("superdrop").Share().GetProperty("sessions").EnumerateArray().Any(x => x.GetProperty("code").GetString() != ""));
        await B.WaitUntilStateAsync("Bob sees a code", st => st.Feature("superdrop").Share().GetProperty("sessions").EnumerateArray().Any(x => x.GetProperty("code").GetString() != ""));
    }

    /// <summary>Everything this test wrote where it could leak: the logs, every file under both user data folders, the state of both apps (§21.9).</summary>
    public async Task<List<string>> LeaksOfAsync(string secret)
    {
        var found = new List<string>();
        foreach (var app in new[] { A, B })
        {
            if (app.LogTail(100000).Contains(secret)) found.Add("log of " + app.UserData);
            if (System.Text.Json.JsonSerializer.Serialize((await app.StateAsync()).Features).Contains(secret)) found.Add("state of " + app.UserData);
        }
        foreach (var folder in new[] { Anna.UserData, Bob.UserData })
            foreach (var file in Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories))
            {
                try { using var fs = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete); using var r = new StreamReader(fs); if (r.ReadToEnd().Contains(secret)) found.Add(file); }
                catch (IOException) { }
            }
        return found;
    }

    public async ValueTask DisposeAsync()
    {
        try { await A.DisposeAsync(); } catch { }
        try { await B.DisposeAsync(); } catch { }
        Room.Dispose();
    }
}

/// <summary>Anna, Bob and Carl in a row, 5 m apart, a radio that reaches 6 m: Anna hears Bob, Bob hears Carl, Anna does not hear Carl, and Carl is on another network.</summary>
internal sealed class FarRoom : IAsyncDisposable
{
    public NearRoom Room { get; } = new();
    public SuperExplorerApp A = null!, B = null!, C = null!;
    public NearRoom.Member Anna = null!, Bob = null!, Carl = null!;

    public static async Task<FarRoom> StartAsync(bool annaTrustsCarl = true, string appearance = "light", string addresses = "loopback", bool carlTrustsAnna = true)
    {
        var s = new FarRoom();
        var room = s.Room;
        s.Anna = await room.MakeAsync("Anna-PC", 0, 0);
        s.Bob = await room.MakeAsync("Bob-PC", 5, 0);
        s.Carl = await room.MakeAsync("Carl-PC", 10, 0);
        NearRoom.Prepare([s.Anna, s.Bob, s.Carl], trustAll: false);
        SuperDropTrusted.Trust(s.Anna.UserData, annaTrustsCarl ? [(s.Bob.Id, "Bob-PC"), (s.Carl.Id, "Carl-PC")] : [(s.Bob.Id, "Bob-PC")]);
        SuperDropTrusted.Trust(s.Bob.UserData, (s.Anna.Id, "Anna-PC"), (s.Carl.Id, "Carl-PC"));
        SuperDropTrusted.Trust(s.Carl.UserData, annaTrustsCarl && carlTrustsAnna ? [(s.Anna.Id, "Anna-PC"), (s.Bob.Id, "Bob-PC")] : [(s.Bob.Id, "Bob-PC")]);
        var range = new Dictionary<string, string> { ["SE_SUPERDROP_BLUETOOTH_RANGE"] = "6", ["SE_SUPERDROP_PASSON_ADDRESSES"] = addresses };
        s.A = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: s.Anna.UserData, appearance: appearance, env: room.Launch(s.Anna, appearance, range).Env);
        s.B = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: s.Bob.UserData, env: room.Launch(s.Bob, "light", range).Env);
        var c1 = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: s.Carl.UserData, env: room.Launch(s.Carl, "light", range).Env);
        foreach (var app in new[] { s.A, s.B, c1 }) await app.OpenMap();
        // keys are handed over on the network, inside the authenticated line
        await s.B.WaitBtAsync("Bob holds Carl's key", bt => bt.GetProperty("held").EnumerateArray().Any(x => x.GetString() == s.Carl.Id));
        if (annaTrustsCarl) await s.A.WaitBtAsync("Anna holds Carl's key", bt => bt.GetProperty("held").EnumerateArray().Any(x => x.GetString() == s.Carl.Id));
        await s.A.WaitBtAsync("Anna holds Bob's key", bt => bt.GetProperty("held").EnumerateArray().Any(x => x.GetString() == s.Bob.Id));
        await c1.QuitAsync();
        s.C = await SuperExplorerApp.LaunchAsync(room.Files.Path, userData: s.Carl.UserData, env: room.Launch(s.Carl, "light", range, room.Another()).Env);
        await s.C.OpenMap();
        await s.A.WaitUntilStateAsync("Carl left Anna's network", st => st.Feature("superdrop").Peer("Carl-PC") is not { } p || p.GetProperty("offline").GetBoolean());   // a trusted computer that stops announcing stays, grey
        return s;
    }

    public Task HelpAsync(SuperExplorerApp app, bool on) => app.SendAsync("superdrop.e2e-passon-help", new Dictionary<string, object?> { ["on"] = on });

    public async ValueTask DisposeAsync()
    {
        foreach (var app in new[] { A, B, C }) { try { await app.DisposeAsync(); } catch { } }
        Room.Dispose();
    }
}
