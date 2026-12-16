using System.Diagnostics;
using System.Text.Json;
using SuperExplorer.E2EKit;
using Xunit.Abstractions;

namespace SuperExplorer.E2E.Tests;

/// <summary>
/// w_34 · HTML in the preview pane: the walls round a page, each proven ALONE by a listener on loopback (TCP and UDP). The walls a
/// test takes away are <c>SE_HTML_WALLS_OFF</c> (csp, rules, proxy, input, lockdown, folder); <c>SE_HTML_PROXY_PORT</c> points the
/// browser's proxy at a listener of the test's, so it can hear what the proxy catches. Fixture folders only; nothing real is read.
/// </summary>
public class W34_PreviewHtmlTests(ITestOutputHelper output)
{
    private static JsonElement Preview(AppState state) => state.Feature("preview");
    private static JsonElement Renderer(AppState state) => Preview(state).GetProperty("rendererState");
    private static string? Title(AppState state) =>
        Preview(state).TryGetProperty("rendererState", out var r) && r.ValueKind == JsonValueKind.Object && r.TryGetProperty("title", out var t) && t.ValueKind == JsonValueKind.String ? t.GetString() : null;

    private static async Task ShowPage(SuperExplorerApp app, string path)
    {
        await app.CommandAsync("preview.toggle");
        await app.WaitUntilStateAsync("the pane is shown", s => Preview(s).GetProperty("shown").GetBoolean());
        await app.SelectAsync("entry:" + path);
    }

    private static Task<AppState> WaitTitle(SuperExplorerApp app, Func<string, bool> condition, string what, int seconds = 40) =>
        app.WaitUntilStateAsync(what, s => Title(s) is { } t && condition(t), TimeSpan.FromSeconds(seconds));

    /// <summary>The fixture of every hostile test: the page in site/, a picture beside it and one outside.</summary>
    private static Fixture Hostile(LoopbackListener tcp, DatagramListener udp)
    {
        var fx = Fixture.Make();
        fx.Write("outside.png", HostilePage.Png);
        fx.Write("site/own.png", HostilePage.Png);
        fx.Write("site/page.html", HostilePage.Html(tcp.Port, udp.Port, new Uri(fx.At("outside.png")).AbsoluteUri));
        return fx;
    }

    private async Task<(string Title, AppState State, LoopbackListener Tcp, LoopbackListener Proxy, DatagramListener Udp)> RunHostile(string off, Func<LoopbackListener, DatagramListener, LoopbackListener, Task>? after = null, string? shot = null)
    {
        using var tcp = new LoopbackListener();
        using var proxy = new LoopbackListener();
        using var udp = new DatagramListener();
        using var fx = Hostile(tcp, udp);
        string title = "";
        AppState last = null!;
        await SuperExplorerApp.WithAppAsync(fx.At("site"), async app =>
        {
            await ShowPage(app, fx.At("site/page.html"));
            last = await WaitTitle(app, t => t.StartsWith("done:"), "the page has run");
            title = Title(last)!;
            await Task.Delay(2000); // a connection that is going to be made has been made
            if (shot != null) app.Screenshot(shot);
            last = await app.StateAsync();
        }, env: new Dictionary<string, string> { ["SE_HTML_WALLS_OFF"] = off, ["SE_HTML_PROXY_PORT"] = proxy.Port.ToString() });
        output.WriteLine($"[off: {off}] tcp {tcp.Connections} [{string.Join(",", tcp.Heard)}] proxy {proxy.Connections} udp {udp.Datagrams}");
        output.WriteLine(title);
        return (title, last, tcp, proxy, udp);
    }

    private static readonly string[] Everything =
    [
        "fetch", "xhr", "beacon(POST)", "websocket", "eventsource", "newimage", "worker", "import.js", "stylesheet", "script", "img", "prefetch",
        "iframe", "audio", "object", "embed", "cssbackground", "form", "location", "link", "ping", "metarefresh", "dnsprefetch", "cssimport",
    ];

    private static void NoneOf(LoopbackListener listener, params string[] tags)
    {
        var heard = listener.Heard;
        foreach (var tag in tags) Assert.DoesNotContain(tag, heard);
    }

    // MARK: rendered and source

    [Fact]
    public async Task APageIsDrawnWithARenderedAndSourceSwitch()
    {
        using var fx = Fixture.Make();
        fx.Write("page.html", "<!doctype html><html><head><title>Hello</title><style>h1{color:#c00}</style></head><body><h1>Rendered heading</h1><script>document.title='ran '+(40+2)</script></body></html>");
        fx.Write("notes.txt", "not a page");
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await ShowPage(app, fx.At("page.html"));
            var state = await WaitTitle(app, t => t == "ran 42", "the page's script ran");
            Assert.Equal("preview.html", Preview(state).GetProperty("renderer").GetString());
            var r = Renderer(state);
            Assert.Equal("rendered", r.GetProperty("mode").GetString());
            Assert.Equal("ready", r.GetProperty("state").GetString());
            Assert.True(r.GetProperty("javaScript").GetBoolean());
            Assert.False(r.GetProperty("hostObjects").GetBoolean());
            Assert.False(r.GetProperty("webMessage").GetBoolean());
            Assert.False(r.GetProperty("devTools").GetBoolean());
            Assert.True(r.GetProperty("muted").GetBoolean());
            Assert.Equal(1, r.GetProperty("allowed").GetInt32());
            Assert.Equal(fx.At("page.html"), r.GetProperty("address").GetString());
            Assert.NotNull(app.Element("preview.html.mode"));
            Assert.Equal("Scripts run without a network here, and clicks are off. Open in a browser to use the page.", app.Element("preview.html.note")?.Name);
            app.Screenshot("w_34-html-rendered");

            // Source: the page's text, in the same pane
            await app.CommandAsync("preview.html.source");
            state = await app.WaitUntilStateAsync("the source", s => Preview(s).TryGetProperty("rendererState", out var x) && x.TryGetProperty("sourceState", out var ss) && ss.GetString() == "ready" && x.GetProperty("mode").GetString() == "source");
            Assert.Contains("<h1>Rendered heading</h1>", Renderer(state).GetProperty("source").GetString());
            Assert.Null(Title(state)); // the web view is gone while the source shows
            var web = state.Feature("preview-html").GetProperty("stats");
            Assert.Equal(0, web.GetProperty("liveWebViews").GetInt32());
            app.Screenshot("w_34-html-source");

            // back to the page: a new web view, in the mode the user chose
            await app.CommandAsync("preview.html.rendered");
            await WaitTitle(app, t => t == "ran 42", "the page again");

            // another kind of file is not this renderer's
            await app.SelectAsync("entry:" + fx.At("notes.txt"));
            state = await app.WaitUntilStateAsync("the card", s => Preview(s).GetProperty("title").GetString() == "notes.txt");
            Assert.NotEqual("preview.html", Preview(state).GetProperty("renderer").GetString());
            state = await app.WaitUntilStateAsync("the web view is let go", s => s.Feature("preview-html").GetProperty("stats").GetProperty("liveWebViews").GetInt32() == 0);
        });
    }

    [Fact]
    public async Task ArrowingThroughPagesMakesOneWebViewAndAPageTooBigIsNotDrawn()
    {
        using var fx = Fixture.Make();
        for (var i = 0; i < 6; i++) fx.Write($"p{i}.html", $"<html><body><script>document.title='page {i}'</script></body></html>");
        fx.Write("big.html", "<html><head><title>big</title></head><body>" + new string('x', 9 * 1024 * 1024) + "</body></html>");
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await app.CommandAsync("preview.toggle");
            await app.WaitUntilStateAsync("the pane is shown", s => Preview(s).GetProperty("shown").GetBoolean());
            await app.SelectAsync("entry:" + fx.At("p0.html"));
            await WaitTitle(app, t => t == "page 0", "the first page");
            for (var i = 0; i < 5; i++) app.PostKey("down"); // arrowing: faster than the selection rests
            await WaitTitle(app, t => t == "page 5", "the last page");
            var made = (await app.StateAsync()).Feature("preview-html").GetProperty("stats").GetProperty("webViewsMade").GetInt32();
            Assert.InRange(made, 1, 3); // the first page and the one it ended on, not one per page

            // over 8 MiB: not drawn, its Source still shows
            await app.SelectAsync("entry:" + fx.At("big.html"));
            var state = await app.WaitUntilStateAsync("too big", s => Preview(s).TryGetProperty("rendererState", out var r) && r.ValueKind == JsonValueKind.Object && r.TryGetProperty("state", out var st) && st.GetString() == "tooBig");
            Assert.Contains("too big", Renderer(state).GetProperty("message").GetString());
            await app.CommandAsync("preview.html.source");
            state = await app.WaitUntilStateAsync("its source", s => Renderer(s).GetProperty("sourceState").GetString() == "ready");
            Assert.Equal("Showing the first 1 MB", Renderer(state).GetProperty("note").GetString());
            await app.CommandAsync("preview.html.rendered");
        });
    }

    // MARK: the walls, each proven alone

    [Fact]
    public async Task AllWallsUp_NothingLeavesTheApp()
    {
        var (title, state, tcp, _, udp) = await RunHostile("", shot: "w_34-html-hostile-page");
        Assert.Equal(0, tcp.Connections);
        Assert.Equal(0, udp.Datagrams);
        // the page ran, and found every door shut
        foreach (var gone in new[] { "xhr:TypeError", "beacon:TypeError", "websocket:TypeError", "eventsource:TypeError", "worker:TypeError", "rtc:TypeError", "rtc-turn:TypeError", "sound:TypeError", "speech:TypeError", "permission:TypeError" })
            Assert.Contains(gone, title);
        Assert.Contains("outside:blocked", title);          // a file: address
        Assert.Contains("relative-outside:blocked", title); // ../outside.png
        Assert.Contains("own:loaded", title);               // its own folder works
        Assert.Contains("storage:ok", title);               // a stand-in in memory: the sandbox's exception would stop an ordinary page halfway
        var r = Renderer(state);
        Assert.Equal(1, r.GetProperty("allowed").GetInt32());
        Assert.Contains(r.GetProperty("blocked").EnumerateArray(), b => b.GetProperty("url").GetString()!.EndsWith("/location"));
        Assert.Contains(r.GetProperty("blocked").EnumerateArray(), b => b.GetProperty("url").GetString()!.EndsWith("/iframe"));
        Assert.Equal("", state.Feature("preview-html").GetProperty("stats").GetProperty("wallsOff").GetString());
    }

    [Fact]
    public async Task Control_WithTheWallsDownTheListenersHearTheSamePage()
    {
        var (title, _, tcp, _, udp) = await RunHostile("csp,rules,proxy,lockdown,folder");
        foreach (var tag in new[] { "fetch", "xhr", "websocket", "beacon(POST)", "eventsource", "img", "stylesheet", "script", "iframe" }) Assert.Contains(tag, tcp.Heard);
        Assert.True(udp.Datagrams > 0, "WebRTC reached the UDP listener");
        Assert.Contains("rtc:ok", title);
    }

    [Fact]
    public async Task TheContentSecurityPolicyAlone()
    {
        var (_, _, tcp, _, udp) = await RunHostile("rules,proxy,lockdown,folder");
        // every fetch, image, script, frame, form and socket is refused by the page's own policy …
        NoneOf(tcp, "fetch", "xhr", "beacon(POST)", "websocket", "eventsource", "newimage", "worker", "import.js", "stylesheet", "script", "img",
            "prefetch", "iframe", "audio", "object", "embed", "cssbackground", "form");
        // … but not a navigation of the page itself, a preconnect, or WebRTC (measured): the walls below are for those
        Assert.True(udp.Datagrams > 0);
    }

    [Fact]
    public async Task TheProxyAlone()
    {
        var (_, _, tcp, proxy, _) = await RunHostile("csp,rules,lockdown,folder");
        Assert.Equal(0, tcp.Connections);            // not one connection to the server …
        Assert.True(proxy.Connections > 0);          // … everything went to the proxy's port (on the real black hole nobody listens)
    }

    [Fact]
    public async Task TheLockdownAlone()
    {
        var (title, _, tcp, _, udp) = await RunHostile("csp,rules,proxy,folder");
        Assert.Equal(0, udp.Datagrams);              // WebRTC: the one thing that leaves past a policy, a request filter and a proxy
        Assert.Contains("rtc:TypeError", title);
        NoneOf(tcp, "websocket", "beacon(POST)", "eventsource", "xhr", "worker");
    }

    [Fact]
    public async Task TheRequestFilterAlone()
    {
        var (_, state, tcp, _, _) = await RunHostile("csp,proxy,lockdown,folder");
        // what the filter sees it answers itself; it is not a firewall (media, sockets and beacons do not pass through it) — the other walls are
        NoneOf(tcp, "stylesheet", "script", "img", "object", "embed");
        Assert.True(state.Feature("preview-html").GetProperty("stats").GetProperty("requestsBlocked").GetInt32() > 5);
    }

    [Fact]
    public async Task ThePageCannotReadOutsideItsFolder_AndWithTheFolderRuleDownItCan()
    {
        var (title, state, _, _, _) = await RunHostile("csp,rules,proxy"); // only the folder wall (and the lockdown, which stops window.open) is up
        Assert.Contains("relative-outside:blocked", title);
        Assert.Contains(Renderer(state).GetProperty("served").EnumerateArray(), s => s.GetProperty("status").GetInt32() == 403 && s.GetProperty("path").GetString()!.EndsWith("/outside.png"));
        // control: with only the folder rule down, the same address reads the file outside
        var down = await RunHostile("csp,rules,proxy,folder");
        Assert.Contains(Renderer(down.State).GetProperty("served").EnumerateArray(), s => s.GetProperty("status").GetInt32() == 200 && s.GetProperty("path").GetString()!.EndsWith("/outside.png"));
        Assert.Contains("relative-outside:loaded", down.Title);
    }

    // MARK: its own folder, links

    [Fact]
    public async Task TheFoldersOwnFilesWork_AndALinkOutOfTheFolderIsRefused()
    {
        using var fx = Fixture.Make();
        fx.Write("secret/secret.js", "document.title='SECRET-READ'");
        fx.Write("site/app.js", "document.title='own script ran'");
        fx.Write("site/style.css", "body{background:#eef}");
        fx.Write("site/page.html", "<html><head><link rel=stylesheet href=style.css><script src=app.js></script></head><body>x" +
            "<script src='linked/secret.js'></script><img src=linked/own.png></body></html>");
        // a junction below the page's folder that leads to a folder outside it
        var link = fx.At("site/linked");
        var made = Process.Start(new ProcessStartInfo("cmd.exe") { UseShellExecute = false, CreateNoWindow = true, ArgumentList = { "/c", "mklink", "/J", link, fx.At("secret") } })!;
        await made.WaitForExitAsync();
        Assert.True(Directory.Exists(link));
        try
        {
            await SuperExplorerApp.WithAppAsync(fx.At("site"), async app =>
            {
                await ShowPage(app, fx.At("site/page.html"));
                var state = await WaitTitle(app, t => t == "own script ran", "the folder's script ran");
                await Task.Delay(500);
                state = await app.StateAsync();
                Assert.Equal("own script ran", Title(state)); // the linked script never ran
                var served = Renderer(state).GetProperty("served").EnumerateArray().ToList();
                Assert.Contains(served, s => s.GetProperty("path").GetString()!.EndsWith("/style.css") && s.GetProperty("status").GetInt32() == 200);
                Assert.Contains(served, s => s.GetProperty("path").GetString()!.EndsWith("/linked/secret.js") && s.GetProperty("status").GetInt32() == 403);
                Assert.Equal("a link", served.First(s => s.GetProperty("path").GetString()!.EndsWith("/linked/secret.js")).GetProperty("reason").GetString());
            });
        }
        finally { Directory.Delete(link); } // the link only
        Assert.True(File.Exists(fx.At("secret/secret.js")));
    }

    // MARK: no clicks, no keys, no keyboard

    private static readonly string InputPage = """
        <html><head><title>quiet</title></head><body style="margin:0;height:3000px"><input id=f autofocus style="width:100%;height:80px">
        <script>
        ['mousedown','mouseup','click','keydown','keypress','keyup','pointerdown','focusin','wheel'].forEach(function(t){
          window.addEventListener(t,function(e){document.title=t;},true);});
        window.focus(); document.getElementById('f').focus();
        </script></body></html>
        """;

    [Fact]
    public async Task ClicksAndKeysNeverReachThePage_AndWithTheWallDownTheyDo()
    {
        using var fx = Fixture.Make();
        fx.Write("page.html", InputPage);
        fx.Write("other.txt", "x");
        foreach (var (off, reaches) in new[] { ("", false), ("input", true) })
        {
            await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
            {
                await ShowPage(app, fx.At("page.html"));
                var state = await WaitTitle(app, t => t == "quiet" || t == "focusin", "the page is up");
                await Task.Delay(500);
                var web = await app.WaitForElementAsync("preview.html.stage");
                Assert.False(web.Bounds.IsEmpty);
                await app.ClickAtAsync(web.Bounds.X + web.Bounds.Width / 2, web.Bounds.Y + 40);
                await app.KeyAsync("a");
                await Task.Delay(800);
                state = await app.StateAsync();
                var title = Title(state);
                output.WriteLine($"[input wall {(off == "" ? "up" : "down")}] page title after click and key: {title}; focus {Renderer(state).GetProperty("webHasFocus")}; hit-testable {Renderer(state).GetProperty("hitTestVisible")}");
                if (reaches) Assert.Contains(title, new[] { "mousedown", "mouseup", "click", "keydown", "keypress", "keyup", "focusin", "pointerdown" });
                else
                {
                    Assert.True(title is "quiet" or "focusin", $"the page heard '{title}'"); // 'focusin' is the page's own autofocus before anyone clicked
                    Assert.NotEqual("Focused", Renderer(state).GetProperty("webHasFocus").GetString());
                }
            }, env: new Dictionary<string, string> { ["SE_HTML_WALLS_OFF"] = off });
        }
    }

    // MARK: the process ends with the preview

    [Fact]
    public async Task APageThatLoopsForEverEndsWithThePreview()
    {
        using var fx = Fixture.Make();
        fx.Write("loop.html", "<html><body><script>setTimeout(function(){while(true){}},300)</script></body></html>");
        fx.Write("other.txt", "x");
        await SuperExplorerApp.WithAppAsync(fx.Path, async app =>
        {
            await ShowPage(app, fx.At("loop.html"));
            await Task.Delay(2500);
            var pids = (await app.SendAsync("preview-html.e2e-renderers")).GetProperty("pids").EnumerateArray().Select(p => p.GetInt32()).ToList();
            Assert.NotEmpty(pids);
            var pid = pids[0];
            using var process = Process.GetProcessById(pid);
            var before = process.TotalProcessorTime;
            await Task.Delay(1000);
            process.Refresh();
            var busy = (process.TotalProcessorTime - before).TotalMilliseconds;
            output.WriteLine($"the looping renderer {pid} used {busy:0} ms of CPU in 1000 ms");
            Assert.True(busy > 500, "the page is looping");

            // the selection moves on: the process goes with it
            await app.SelectAsync("entry:" + fx.At("other.txt"));
            var clock = Stopwatch.StartNew();
            while (clock.Elapsed < TimeSpan.FromSeconds(12))
            {
                try { using var still = Process.GetProcessById(pid); if (still.HasExited) break; }
                catch (ArgumentException) { break; }
                await Task.Delay(200);
            }
            output.WriteLine($"the renderer was gone {clock.Elapsed.TotalSeconds:0.0} s after the selection moved on");
            Assert.True(RendererGone(pid), "the looping renderer is still alive");
            var processes = (await app.StateAsync()).Feature("preview-html").GetProperty("processes");
            output.WriteLine(processes.ToString());
            // the app answered all the while (this very call), and nothing is left to run
            Assert.Equal(0, (await app.StateAsync()).Feature("preview-html").GetProperty("stats").GetProperty("liveWebViews").GetInt32());
        });
    }

    private static bool RendererGone(int pid)
    {
        try { using var p = Process.GetProcessById(pid); return p.HasExited; }
        catch (ArgumentException) { return true; }
    }
}
