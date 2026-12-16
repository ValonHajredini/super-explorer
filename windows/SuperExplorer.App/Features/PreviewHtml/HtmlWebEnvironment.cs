using System.Net;
using System.Net.Sockets;
using Microsoft.Web.WebView2.Core;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.PreviewHtml;

/// <summary>
/// The ONE browser environment every HTML preview uses (WebView2 starts one browser process per user data folder and per set of
/// switches, so the switches are the app's, not the page's). Its user data folder is a throwaway folder of its own (never the user's
/// profile: no cookies, no cache, no history, no saved logins), swept at the next start when the app died without removing it.
/// The browser is started with a proxy that is a port nobody listens on, WebRTC limited to proxied UDP, nothing predicted or
/// preconnected, and sound only after a gesture (<see cref="HtmlPreview.BrowserArguments"/>). Under e2e the walls a test takes
/// away (<c>SE_HTML_WALLS_OFF</c>) are read once, here, because the switches are fixed for the browser's whole life.
/// </summary>
internal static class HtmlWebEnvironment
{
    private static Task<CoreWebView2Environment>? created;
    private static Socket? blackHole;

    public static HtmlWall WallsOff { get; private set; }
    public static int BlackHolePort { get; private set; }
    public static string? Failure { get; private set; }
    public static string? UserDataFolder { get; private set; }

    /// <summary>The walls that are up for a page (all of them outside a test).</summary>
    public static bool Up(HtmlWall wall) => (WallsOff & wall) == 0;

    public static Task<CoreWebView2Environment> GetAsync(WindowContext window)
    {
        if (created is { IsFaulted: false, IsCanceled: false }) return created;
        return created = CreateAsync(window);
    }

    private static async Task<CoreWebView2Environment> CreateAsync(WindowContext window)
    {
        var e2e = window.Services.Environment.IsE2E;
        WallsOff = e2e ? HtmlWalls.Parse(Environment.GetEnvironmentVariable("SE_HTML_WALLS_OFF")) : HtmlWall.None;
        // a port that is bound and never listens: a connection to it is refused at once, and nothing can come out of it
        if (e2e && int.TryParse(Environment.GetEnvironmentVariable("SE_HTML_PROXY_PORT"), out var chosen) && chosen is > 0 and < 65536) BlackHolePort = chosen;
        else
        {
            blackHole = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp) { ExclusiveAddressUse = true };
            blackHole.Bind(new IPEndPoint(IPAddress.Loopback, 0));
            BlackHolePort = ((IPEndPoint)blackHole.LocalEndPoint!).Port;
        }

        var root = e2e ? Path.Combine(window.Services.Environment.UserData, "html-preview")
            : Path.Combine(Path.GetTempPath(), "SuperExplorer", "html-preview");
        SweepOld(root);
        UserDataFolder = Path.Combine(root, Environment.ProcessId.ToString());
        Directory.CreateDirectory(UserDataFolder);
        AppDomain.CurrentDomain.ProcessExit += (_, _) => Remove();

        var options = new CoreWebView2EnvironmentOptions { AdditionalBrowserArguments = HtmlPreview.BrowserArguments(WallsOff, BlackHolePort) };
        try
        {
            var environment = await CoreWebView2Environment.CreateWithOptionsAsync(null, UserDataFolder, options);
            environment.BrowserProcessExited += (_, _) => created = null; // the next page starts a new browser
            Failure = null;
            return environment;
        }
        catch (Exception error)
        {
            Failure = error.Message;
            throw;
        }
    }

    /// <summary>Folders of earlier runs whose process is gone (a crash, a kill): nothing in them is of any use.</summary>
    private static void SweepOld(string root)
    {
        try
        {
            if (!Directory.Exists(root)) return;
            foreach (var folder in Directory.EnumerateDirectories(root))
            {
                if (!int.TryParse(Path.GetFileName(folder), out var pid) || pid == Environment.ProcessId) continue;
                try { System.Diagnostics.Process.GetProcessById(pid).Dispose(); continue; } // still running: not ours to remove
                catch (ArgumentException) { }
                try { Directory.Delete(folder, true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>At exit: what the pages left behind goes with them.</summary>
    public static void Remove()
    {
        if (UserDataFolder == null) return;
        try { Directory.Delete(UserDataFolder, true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

/// <summary>What happened to the pages, for the driver's state (<c>features["preview-html"]</c>).</summary>
internal static class HtmlStats
{
    private static int webViewsMade, live, served, refused, blockedRequests, resourcesBlocked;

    public static void Made() { Interlocked.Increment(ref webViewsMade); Interlocked.Increment(ref live); }
    public static void Let() => Interlocked.Decrement(ref live);
    public static void Served() => Interlocked.Increment(ref served);
    public static void Refused() => Interlocked.Increment(ref refused);
    public static void RequestBlocked() => Interlocked.Increment(ref blockedRequests);

    public static object State => new
    {
        webViewsMade = Volatile.Read(ref webViewsMade), liveWebViews = Volatile.Read(ref live),
        served = Volatile.Read(ref served), refused = Volatile.Read(ref refused), requestsBlocked = Volatile.Read(ref blockedRequests),
        resourcesBlocked,
        wallsOff = HtmlWalls.Describe(HtmlWebEnvironment.WallsOff), proxyPort = HtmlWebEnvironment.BlackHolePort,
        environmentFailure = HtmlWebEnvironment.Failure,
    };
}
