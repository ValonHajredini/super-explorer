using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>What the Super Drop tests share: a folder that is the "network", apps with their own name and hardware, and the state of the map.</summary>
internal static class SuperDropFixtures
{
    public static Fixture Network() => Fixture.Make(prefix: "se-superdrop-net");

    public static AppLaunch Computer(Fixture network, Fixture files, string name, string? networkId = null, string appearance = "light", string? userData = null,
        IReadOnlyDictionary<string, string>? more = null)
    {
        var env = new Dictionary<string, string>
        {
            ["SE_SUPERDROP_NETWORK_DIR"] = network.Path, ["SE_SUPERDROP_NAME"] = name, ["SE_SUPERDROP_HARDWARE_ID"] = "hw-" + name,
        };
        if (networkId != null) env["SE_SUPERDROP_NETWORK_ID"] = networkId;
        foreach (var (key, value) in more ?? new Dictionary<string, string>()) env[key] = value;
        return new AppLaunch(files.Path, UserData: userData, Appearance: appearance, Env: env);
    }

    public static async Task<JsonElement> Drop(this SuperExplorerApp app) => (await app.StateAsync()).Feature("superdrop");

    public static async Task OpenMap(this SuperExplorerApp app)
    {
        try { await app.CommandAsync("superdrop.open"); }
        catch (E2EException e) { throw new E2EException(e.Message + "\n" + app.LogTail(40) + "\nSTDERR:\n" + (File.Exists(Path.Combine(app.UserData, "stderr.log")) ? File.ReadAllText(Path.Combine(app.UserData, "stderr.log")) : "")); }
        await app.WaitUntilStateAsync("the map is open", s => s.Feature("superdrop").GetProperty("started").GetBoolean() && s.Window.Tabs.Any(t => t.Panes.Any(p => p.ViewMode == "superdrop")));
        await app.WaitForElementAsync("superdrop.me");
    }

    public static string MyId(this JsonElement drop) => drop.GetProperty("me").GetProperty("id").GetString()!;

    public static JsonElement? Peer(this JsonElement drop, string name) =>
        drop.GetProperty("peers").EnumerateArray().Cast<JsonElement?>().FirstOrDefault(p => p!.Value.GetProperty("name").GetString() == name);

    /// <summary>Waits until this app's map lists these computers (by name) and nobody else.</summary>
    public static Task<AppState> SeesExactly(this SuperExplorerApp app, params string[] names) =>
        app.WaitUntilStateAsync("sees " + string.Join(", ", names), s =>
            s.Feature("superdrop").GetProperty("peers").EnumerateArray().Select(p => p.GetProperty("name").GetString()!).Order().SequenceEqual(names.Order()));
}

/// <summary>Computers that trust each other: each is launched once to make its key, then the trust files are written and they come back with the same user data.</summary>
internal static class SuperDropTrusted
{
    public static async Task<string> MakeIdentity(Fixture network, Fixture files, string name, string userData)
    {
        string id;
        await using (var app = await SuperExplorerApp.LaunchAsync(files.Path, userData: userData, env: SuperDropFixtures.Computer(network, files, name).Env))
        {
            await app.OpenMap();
            id = (await app.Drop()).MyId();
        }
        await Task.Delay(1500); // the copy's single-instance claim is let go a moment after it quit: the next launch with this user data must not meet it
        return id;
    }

    public static void Trust(string userData, params (string Id, string Name)[] trusted)
    {
        var folder = Path.Combine(userData, "settings");
        Directory.CreateDirectory(folder);
        var items = string.Join(",", trusted.Select(t => $"{{\"id\":\"{t.Id}\",\"name\":\"{t.Name}\",\"since\":1700000000}}"));
        File.WriteAllText(Path.Combine(folder, "superdrop-trust.json"), $"{{\"trusted\":[{items}],\"blocked\":[]}}");
    }
}
