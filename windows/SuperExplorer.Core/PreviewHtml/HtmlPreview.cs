using System.Text;

namespace SuperExplorer.Core;

/// <summary>
/// The rules of the HTML preview (w_34, the Mac's P4), decided without a web view so they are unit-tested: which files are pages, the
/// address a page is drawn at, the Content-Security-Policy, the browser switches and the script that runs before the page's own.
/// A local page is untrusted content: scripts run, and nothing in it may reach the network, read outside its own folder, reach the
/// app, make a noise, ask the user anything, take the keyboard or outlive the preview. See "HTML and ZIP in the preview pane" in
/// windows\README.md for the walls and what each was measured to cover on WebView2.
/// </summary>
public static class HtmlPreview
{
    /// <summary>
    /// The page's own address. <c>.invalid</c> never resolves (RFC 6761): a request that were ever to leave the app's own handler
    /// would still find no server. The app answers every request to it itself (WebResourceRequested); no file: URL is ever used.
    /// </summary>
    public const string Host = "se-preview.invalid";
    public const string Origin = "https://" + Host;

    /// <summary>A document over 8 MiB is not drawn (its Source still shows); one resource over 16 MiB is refused; one showing may read
    /// 2,000 files / 256 MiB (a script can ask for ever).</summary>
    public const long MaxDocumentBytes = 8L << 20, MaxResourceBytes = 16L << 20, MaxBytesPerShowing = 256L << 20;
    public const int MaxFilesPerShowing = 2000;

    /// <summary>How long the selection must rest before a web view is made: arrowing through a folder of pages makes one.</summary>
    public const int RestMilliseconds = 120;

    public static readonly IReadOnlySet<string> PageExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "html", "htm", "xhtml" };

    public static bool IsPage(string extension) => PageExtensions.Contains(extension.TrimStart('.'));

    /// <summary>What a page may load from its own folder, and what the answer says it is. Nothing else is ever served.</summary>
    public static readonly IReadOnlyDictionary<string, string> ResourceTypes = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
    {
        ["css"] = "text/css", ["js"] = "text/javascript", ["mjs"] = "text/javascript",
        ["png"] = "image/png", ["jpg"] = "image/jpeg", ["jpeg"] = "image/jpeg", ["gif"] = "image/gif", ["webp"] = "image/webp",
        ["bmp"] = "image/bmp", ["ico"] = "image/x-icon", ["avif"] = "image/avif", ["svg"] = "image/svg+xml",
        ["woff"] = "font/woff", ["woff2"] = "font/woff2", ["ttf"] = "font/ttf", ["otf"] = "font/otf",
    };

    /// <summary>The path part of the address of a file or folder: "C:\a b\c.html" → "/C:/a%20b/c.html"; a network path "\\srv\share\x" → "/unc/srv/share/x".</summary>
    public static string UrlPath(string path)
    {
        var full = path.Replace('/', '\\');
        string[] parts;
        if (full.StartsWith(@"\\", StringComparison.Ordinal)) parts = new[] { "unc" }.Concat(full[2..].Split('\\', StringSplitOptions.RemoveEmptyEntries)).ToArray();
        else parts = full.Split('\\', StringSplitOptions.RemoveEmptyEntries);
        return "/" + string.Join('/', parts.Select(p => p.Length == 2 && p[1] == ':' ? p : Uri.EscapeDataString(p)));
    }

    /// <summary>The address the page is loaded at. The modified time is in the query so an edited file is never taken from a cache.</summary>
    public static string DocumentUrl(string path, DateTime? modified) =>
        Origin + UrlPath(path) + (modified is { } m ? "?v=" + m.ToUniversalTime().Ticks : "");

    /// <summary>
    /// The policy sent with every answer. Scripts run (inline, the folder's files, eval and WebAssembly: they change what code runs,
    /// not what it can reach); <c>connect-src 'none'</c> shuts fetch, XHR, WebSocket, EventSource and beacons; no frame, worker, object,
    /// media, form or <c>&lt;base&gt;</c>; and <c>sandbox allow-scripts</c> WITHOUT allow-same-origin: an origin of its own with no
    /// storage, no service worker, no pop-up, dialog, download or top navigation. Never add allow-same-origin.
    /// </summary>
    public const string ContentSecurityPolicy =
        "default-src 'none'; " +
        "script-src " + Origin + " 'unsafe-inline' 'unsafe-eval' 'wasm-unsafe-eval'; " +
        "style-src " + Origin + " 'unsafe-inline'; " +
        "img-src " + Origin + " data: blob:; " +
        "font-src " + Origin + " data:; " +
        "connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; object-src 'none'; media-src 'none'; " +
        "manifest-src 'none'; form-action 'none'; base-uri 'none'; " +
        "sandbox allow-scripts";

    /// <summary>
    /// Runs in every frame before the page's own scripts. It is a belt over the switches the browser has: WebRTC (UDP leaves past a
    /// CSP, a request filter and a proxy), WebTransport, workers, speech and WebAudio (sound), media devices, the clipboard, storage
    /// (the sandbox answers it with an exception that would stop an ordinary page's script halfway: stand in memory ones), and — only
    /// real input, <c>isTrusted</c> — clicks and keys, stopped before the page sees them.
    /// </summary>
    public static string GuardScript(bool lockdown, bool input)
    {
        var script = new StringBuilder("(function(){'use strict';\n");
        script.Append("function gone(o,n){try{Object.defineProperty(o,n,{value:undefined,configurable:false,writable:false});}catch(e){try{delete o[n];}catch(e2){}}}\n");
        if (lockdown)
        {
            script.Append("""
                ['RTCPeerConnection','webkitRTCPeerConnection','RTCDataChannel','RTCSessionDescription','RTCIceCandidate','WebTransport',
                 'Worker','SharedWorker','AudioContext','webkitAudioContext','OfflineAudioContext','Audio','SpeechSynthesisUtterance',
                 'MediaRecorder','BarcodeDetector','PaymentRequest','Notification','EventSource','XMLHttpRequest','WebSocket','RemotePlayback','Presentation']
                 .forEach(function(n){gone(window,n);});
                try{if(window.SpeechSynthesis&&SpeechSynthesis.prototype)SpeechSynthesis.prototype.speak=function(){};}catch(e){}
                try{HTMLMediaElement.prototype.play=function(){return Promise.reject(new DOMException('blocked','NotAllowedError'));};}catch(e){}
                ['mediaDevices','serviceWorker','clipboard','geolocation','bluetooth','usb','hid','serial','credentials','share','sendBeacon','getUserMedia','permissions','wakeLock']
                 .forEach(function(n){try{Object.defineProperty(Navigator.prototype,n,{get:function(){return undefined;},configurable:true});}catch(e){}});
                try{window.open=function(){return null;};window.print=function(){};window.focus=function(){};}catch(e){}
                """).Append('\n');
            script.Append("""
                function memory(){var d={};return {getItem:function(k){return Object.prototype.hasOwnProperty.call(d,k)?d[k]:null;},
                 setItem:function(k,v){d[k]=String(v);},removeItem:function(k){delete d[k];},clear:function(){d={};},key:function(i){return Object.keys(d)[i]||null;},
                 get length(){return Object.keys(d).length;}};}
                try{Object.defineProperty(window,'localStorage',{value:memory(),configurable:true});Object.defineProperty(window,'sessionStorage',{value:memory(),configurable:true});}catch(e){}
                try{var jar='';Object.defineProperty(Document.prototype,'cookie',{get:function(){return jar;},set:function(v){},configurable:true});}catch(e){}
                """).Append('\n');
        }
        if (input)
        {
            script.Append("""
                ['click','dblclick','auxclick','contextmenu','mousedown','mouseup','pointerdown','pointerup','touchstart','touchend','keydown','keyup','keypress','focusin','focus','wheel','dragstart','submit']
                 .forEach(function(t){window.addEventListener(t,function(e){if(e.isTrusted&&t!=='wheel'){e.stopImmediatePropagation();e.preventDefault();}},true);});
                """).Append('\n');
        }
        return script.Append("})();").ToString();
    }

    /// <summary>
    /// The switches the page's browser is started with. <c>--proxy-server</c> sends everything to a port nobody listens on (loopback is
    /// NOT exempt: <c>&lt;-loopback&gt;</c>); WebRTC may only use a proxy for UDP, which a SOCKS proxy that is not there cannot give;
    /// nothing is predicted, preconnected, synced or reported; sound needs a gesture; and one process lives per page.
    /// </summary>
    public static string BrowserArguments(HtmlWall walls, int blackHolePort)
    {
        var args = new List<string>
        {
            "--disable-features=msSmartScreenProtection,msEdgeSync,NetworkPrediction,Prerender2,PrefetchProxy,OptimizationHints,msWebOOUI,Translate",
            "--disable-background-networking", "--disable-sync", "--no-pings", "--disable-domain-reliability", "--no-first-run",
            "--autoplay-policy=document-user-activation-required",
        };
        if (!walls.HasFlag(HtmlWall.Proxy))
        {
            args.Add($"--proxy-server=socks5://127.0.0.1:{blackHolePort}");
            args.Add("--proxy-bypass-list=<-loopback>");
        }
        if (!walls.HasFlag(HtmlWall.Lockdown))
        {
            args.Add("--force-webrtc-ip-handling-policy=disable_non_proxied_udp");
            args.Add("--webrtc-ip-handling-policy=disable_non_proxied_udp");
        }
        return string.Join(' ', args);
    }
}

/// <summary>The walls round a page. A test takes some away (<c>SE_HTML_WALLS_OFF</c>, only under <c>SE_E2E=1</c>) to prove the rest holds alone.</summary>
[Flags]
public enum HtmlWall
{
    None = 0,
    /// <summary>The Content-Security-Policy header.</summary>
    Csp = 1,
    /// <summary>Every request that is not the page's own folder is answered "blocked" before it leaves the browser.</summary>
    Rules = 2,
    /// <summary>The browser's proxy is a port nobody listens on.</summary>
    Proxy = 4,
    /// <summary>Clicks, keys and the keyboard never reach the page.</summary>
    Input = 8,
    /// <summary>WebRTC, workers, sound, permissions, storage: switched off, and the guard script.</summary>
    Lockdown = 16,
    /// <summary>The resource handler's folder rule: nothing outside the page's folder is read.</summary>
    Folder = 32,
}

public static class HtmlWalls
{
    /// <summary>"csp,rules" → both. Names are case-insensitive; an unknown name is ignored (a typo never turns a wall off by accident... except the one named).</summary>
    public static HtmlWall Parse(string? list)
    {
        var walls = HtmlWall.None;
        foreach (var name in (list ?? "").Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
            if (Enum.TryParse<HtmlWall>(name, ignoreCase: true, out var wall) && wall != HtmlWall.None) walls |= wall;
        return walls;
    }

    public static string Describe(HtmlWall off) => off == HtmlWall.None ? "" : off.ToString().Replace(" ", "").ToLowerInvariant();
}

/// <summary>
/// Allows exactly ONE navigation: the document the preview was asked to load. Every other one — a link, <c>location =</c>,
/// <c>form.submit()</c>, a meta refresh, <c>mailto:</c> or another app's scheme, a download — is refused and counted.
/// </summary>
public sealed class HtmlNavigationGuard(string documentUrl)
{
    private readonly List<(string Url, string Reason)> blocked = [];
    private int allowedCount;

    public int Allowed => allowedCount;
    public IReadOnlyList<(string Url, string Reason)> Blocked => blocked;
    public int PopupsBlocked { get; private set; }

    public bool Allow(string url, bool isMainFrame)
    {
        if (isMainFrame && allowedCount == 0 && string.Equals(url, documentUrl, StringComparison.Ordinal))
        {
            allowedCount++;
            return true;
        }
        if (blocked.Count < 50) blocked.Add((url.Length > 200 ? url[..200] : url, isMainFrame ? (allowedCount == 0 ? "not the document" : "second navigation") : "frame"));
        return false;
    }

    public void PopupBlocked() => PopupsBlocked++;
}
