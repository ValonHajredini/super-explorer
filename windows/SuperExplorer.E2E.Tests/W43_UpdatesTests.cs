using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using SuperExplorer.E2EKit;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// Updates (the Mac's X19, for Windows). The "GitHub" is a listener on this machine's loopback; the app is told where it is with
/// SE_UPDATE_FEED and checks 200 ms after it starts. Nothing is installed: under e2e the app only records the installer it would run.
/// </summary>
public class W43_UpdatesTests
{
    private static readonly TimeSpan Long = TimeSpan.FromSeconds(30);
    private static JsonElement U(AppState s) => s.Feature("updates");
    private static string State(AppState s) => U(s).GetProperty("state").GetString()!;

    private sealed class FakeGitHub : IDisposable
    {
        private readonly HttpListener listener = new();
        private readonly byte[] installer = Encoding.ASCII.GetBytes("pretend installer " + new string('x', 5000));
        public string Tag { get; set; } = "v99.0.0";
        public bool CorruptDigest { get; set; }
        public int Port { get; }
        public FakeGitHub()
        {
            var probe = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
            probe.Start();
            Port = ((IPEndPoint)probe.LocalEndpoint).Port;
            probe.Stop();
            listener.Prefixes.Add($"http://127.0.0.1:{Port}/");
            listener.Start();
            _ = Task.Run(Serve);
        }
        public string Feed => $"http://127.0.0.1:{Port}/latest";
        private async Task Serve()
        {
            while (listener.IsListening)
            {
                HttpListenerContext c;
                try { c = await listener.GetContextAsync(); } catch { return; }
                if (c.Request.Url!.AbsolutePath == "/latest")
                {
                    var sha = Convert.ToHexString(SHA256.HashData(installer)).ToLowerInvariant();
                    if (CorruptDigest) sha = new string('0', 64);
                    var json = JsonSerializer.Serialize(new
                    {
                        tag_name = Tag, draft = false, prerelease = false, html_url = "https://example.invalid/release",
                        assets = new[] { new { name = $"SuperExplorer-{Tag.TrimStart('v')}-setup.exe", browser_download_url = $"http://127.0.0.1:{Port}/setup.exe",
                            size = installer.Length, digest = "sha256:" + sha } },
                    });
                    var body = Encoding.UTF8.GetBytes(json);
                    c.Response.ContentType = "application/json";
                    await c.Response.OutputStream.WriteAsync(body);
                }
                else if (c.Request.Url.AbsolutePath == "/setup.exe") await c.Response.OutputStream.WriteAsync(installer);
                else c.Response.StatusCode = 404;
                c.Response.Close();
            }
        }
        public void Dispose() => listener.Close();
    }

    private static Dictionary<string, string> Env(FakeGitHub gh) =>
        new() { ["SE_UPDATE_FEED"] = gh.Feed, ["SE_UPDATE_FIRST_CHECK_MS"] = "200" };

    [Fact]
    public async Task ANewerReleaseShowsTheGreenButtonAndOneClickDownloadsAndChecksTheInstaller()
    {
        using var fx = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "x" });
        using var gh = new FakeGitHub();
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            var found = await app.WaitUntilStateAsync("update found", s => State(s) == "available", Long);
            Assert.Equal("99.0.0", U(found).GetProperty("available").GetString());
            var button = await app.WaitForElementAsync("updates.button");
            Assert.Contains("99.0.0", button.Name);
            app.Screenshot("w_43-update-button");

            await app.InvokeAsync("updates.button");
            var done = await app.WaitUntilStateAsync("installer downloaded and checked", s => State(s) == "starting", Long);
            Assert.Equal(1, U(done).GetProperty("launches").GetInt32());
            Assert.True(File.Exists(U(done).GetProperty("installer").GetString()!));
        }, env: Env(gh));
    }

    [Fact]
    public async Task ADownloadThatDoesNotMatchItsDigestIsThrownAway()
    {
        using var fx = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "x" });
        using var gh = new FakeGitHub { CorruptDigest = true };
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await app.WaitUntilStateAsync("update found", s => State(s) == "available", Long);
            await app.InvokeAsync("updates.button");
            var failed = await app.WaitUntilStateAsync("refused", s => State(s) == "failed", Long);
            Assert.Contains("match", U(failed).GetProperty("failure").GetString());
            Assert.Equal(0, U(failed).GetProperty("launches").GetInt32());
        }, env: Env(gh));
    }

    [Fact]
    public async Task AnOlderOrEqualReleaseShowsNothing()
    {
        using var fx = Fixture.Make(new Dictionary<string, Fixture.Item> { ["a.txt"] = "x" });
        using var gh = new FakeGitHub { Tag = "v0.0.1" };
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await app.WaitUntilStateAsync("checked", s => State(s) == "uptodate", Long);
            Assert.Null(app.Element("updates.button"));
        }, env: Env(gh));
    }
}
