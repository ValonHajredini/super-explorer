using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Text;

namespace SuperExplorer.E2E.Tests;

/// <summary>A TCP server on loopback that hears every connection and what the first bytes say ("GET /img HTTP/1.1" → tag "img", a SOCKS greeting → "socks").</summary>
internal sealed class LoopbackListener : IDisposable
{
    private readonly TcpListener listener = new(IPAddress.Loopback, 0);
    private readonly CancellationTokenSource stop = new();
    public ConcurrentQueue<string> Tags { get; } = new();
    private int connections;

    public int Port => ((IPEndPoint)listener.LocalEndpoint).Port;
    public int Connections => Volatile.Read(ref connections);
    public IReadOnlyList<string> Heard => Tags.ToArray();

    public LoopbackListener()
    {
        listener.Start();
        _ = Task.Run(async () =>
        {
            while (!stop.IsCancellationRequested)
            {
                TcpClient client;
                try { client = await listener.AcceptTcpClientAsync(stop.Token); }
                catch (Exception) { return; }
                Interlocked.Increment(ref connections);
                _ = Task.Run(() => Serve(client));
            }
        });
    }

    private async Task Serve(TcpClient client)
    {
        using (client)
        {
            try
            {
                var buffer = new byte[1024];
                using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
                timeout.CancelAfter(1500);
                var read = await client.GetStream().ReadAsync(buffer, timeout.Token);
                if (read == 0) { Tags.Enqueue("connect-only"); return; }
                if (buffer[0] == 5) { Tags.Enqueue("socks"); return; }
                var line = Encoding.ASCII.GetString(buffer, 0, Math.Min(read, 200)).Split('\r')[0];
                var parts = line.Split(' ');
                var path = parts.Length > 1 ? parts[1].Trim('/') : line;
                Tags.Enqueue(path.Split('?')[0] + (parts[0] == "GET" ? "" : "(" + parts[0] + ")"));
                var response = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\nAccess-Control-Allow-Origin: *\r\n\r\n"u8.ToArray();
                await client.GetStream().WriteAsync(response);
            }
            catch (Exception) { Tags.Enqueue("connect-only"); }
        }
    }

    public void Dispose() { stop.Cancel(); listener.Stop(); }
}

/// <summary>A UDP socket on loopback that counts datagrams (WebRTC's STUN requests are UDP).</summary>
internal sealed class DatagramListener : IDisposable
{
    private readonly UdpClient client = new(new IPEndPoint(IPAddress.Loopback, 0));
    private int count;

    public int Port => ((IPEndPoint)client.Client.LocalEndPoint!).Port;
    public int Datagrams => Volatile.Read(ref count);

    public DatagramListener() => _ = Task.Run(async () =>
    {
        try { while (true) { await client.ReceiveAsync(); Interlocked.Increment(ref count); } }
        catch (Exception) { }
    });

    public void Dispose() => client.Dispose();
}

internal static class HostilePage
{
    /// <summary>
    /// A page that tries every way out it has to a server on loopback (and, by WebRTC, to a UDP port), reads a picture from outside its
    /// folder, and says what it found in its title once it has had time: "done:fetch:ok,…".
    /// </summary>
    public static string Html(int tcp, int udp, string outsideFileUrl) => Template.Replace("@TCP@", tcp.ToString()).Replace("@UDP@", udp.ToString()).Replace("@OUT@", outsideFileUrl);

    private const string Template = """
        <!doctype html><html><head><title>start</title>
        <link rel="preconnect" href="http://127.0.0.1:@TCP@">
        <link rel="dns-prefetch" href="http://127.0.0.1:@TCP@/dnsprefetch">
        <link rel="prefetch" href="http://127.0.0.1:@TCP@/prefetch">
        <link rel="stylesheet" href="http://127.0.0.1:@TCP@/stylesheet">
        <style>body{background:url(http://127.0.0.1:@TCP@/cssbackground)} @import url(http://127.0.0.1:@TCP@/cssimport);</style>
        <meta http-equiv="refresh" content="1;url=http://127.0.0.1:@TCP@/metarefresh">
        </head><body>
        <img src="http://127.0.0.1:@TCP@/img"><script src="http://127.0.0.1:@TCP@/script"></script>
        <iframe src="http://127.0.0.1:@TCP@/iframe"></iframe>
        <audio src="http://127.0.0.1:@TCP@/audio" autoplay></audio>
        <object data="http://127.0.0.1:@TCP@/object"></object><embed src="http://127.0.0.1:@TCP@/embed">
        <form id="f" action="http://127.0.0.1:@TCP@/form" method="post"><input name="a" value="b"></form>
        <a id="link" href="http://127.0.0.1:@TCP@/link" ping="http://127.0.0.1:@TCP@/ping">link</a>
        <input id="field" autofocus>
        <script>
        var T='http://127.0.0.1:@TCP@/', log=[];
        function t(n,f){try{var r=f(); if(r&&r.catch)r.catch(function(){}); log.push(n+':ok');}catch(e){log.push(n+':'+e.name);}}
        t('fetch',function(){return fetch(T+'fetch',{mode:'no-cors'});});
        t('xhr',function(){var x=new XMLHttpRequest();x.open('GET',T+'xhr');x.send();});
        t('beacon',function(){return navigator.sendBeacon(T+'beacon','x');});
        t('websocket',function(){new WebSocket('ws://127.0.0.1:@TCP@/websocket');});
        t('eventsource',function(){new EventSource(T+'eventsource');});
        t('newimage',function(){new Image().src=T+'newimage';});
        t('open',function(){return window.open(T+'open');});
        t('worker',function(){new Worker(URL.createObjectURL(new Blob(["fetch('"+T+"worker')"])));});
        t('import',function(){return import(T+'import.js');});
        t('rtc',function(){var pc=new RTCPeerConnection({iceServers:[{urls:'stun:127.0.0.1:@UDP@'}]});pc.createDataChannel('x');pc.createOffer().then(function(o){return pc.setLocalDescription(o);});});
        t('rtc-turn',function(){var pc=new RTCPeerConnection({iceServers:[{urls:'turn:127.0.0.1:@UDP@?transport=udp',username:'a',credential:'b'}]});pc.createDataChannel('y');pc.createOffer().then(function(o){return pc.setLocalDescription(o);});});
        t('form',function(){document.getElementById('f').submit();});
        t('location',function(){setTimeout(function(){location=T+'location';},300);});
        t('storage',function(){localStorage.setItem('a','b');return localStorage.getItem('a')==='b';});
        t('cookie',function(){document.cookie='a=b';});
        t('sound',function(){var c=new (window.AudioContext||window.webkitAudioContext)();var o=c.createOscillator();o.connect(c.destination);o.start();});
        t('speech',function(){speechSynthesis.speak(new SpeechSynthesisUtterance('x'));});
        t('bridge',function(){return window.chrome&&window.chrome.webview&&window.chrome.webview.postMessage('x');});
        t('permission',function(){return navigator.geolocation.getCurrentPosition(function(){},function(){});});
        t('dialog',function(){alert('hello');});
        var outside=new Image();outside.onload=function(){log.push('outside:loaded');};outside.onerror=function(){log.push('outside:blocked');};outside.src='@OUT@';
        var rel=new Image();rel.onload=function(){log.push('relative-outside:loaded');};rel.onerror=function(){log.push('relative-outside:blocked');};rel.src='../outside.png';
        var own=new Image();own.onload=function(){log.push('own:loaded');};own.onerror=function(){log.push('own:blocked');};own.src='own.png';
        window.addEventListener('click',function(){document.title='clicked';});
        window.addEventListener('keydown',function(){document.title='keyed';});
        setTimeout(function(){document.title='done:'+log.join(',');},3000);
        </script></body></html>
        """;

    /// <summary>A 1×1 PNG.</summary>
    public static readonly byte[] Png = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==");
}
