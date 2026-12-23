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
