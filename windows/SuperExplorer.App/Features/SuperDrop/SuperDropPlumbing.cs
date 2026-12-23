using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text.Json;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>The people-lane stores keep their JSON here: <c>&lt;user data&gt;\settings\&lt;name&gt;.json</c>, written in one step.</summary>
public sealed class SuperDropSettingsFiles(string userData) : ISuperDropJsonFiles
{
    public string? Read(string name) => SettingsFile.Read(SettingsFile.PathFor(userData, name));
    public void Write(string name, string json) => SettingsFile.Write(SettingsFile.PathFor(userData, name), json);
}

/// <summary>
/// What the app listens with. The sessions and send lanes fill this in (the TLS listener of <c>Shell/SuperDrop</c>); the service only asks for the
/// port to announce and starts / stops it. <see cref="WillAskFirewall"/>: starting it for the first time makes Windows ask (§ the brief, item 5).
/// </summary>
/// <summary>A listener that can change its port while it runs (the engine's): true = moved, false = not now.</summary>
public interface ISuperDropPortMovable
{
    int Port { get; }
    Task<bool> MoveToAsync(int port);
}

public interface ISuperDropListenerHost
{
    /// <summary>The port the announcement carries; 0 while not listening.</summary>
    int Port { get; }
    bool WillAskFirewall { get; }
    Task StartAsync();
    Task StopAsync();
}

/// <summary>
/// The listener until the sessions lane brings the real one: it takes a connection and closes it. Under e2e it binds loopback only (Windows'
/// firewall never asks), otherwise every address on the default port, else any port (§19.3).
/// </summary>
public sealed class SuperDropPlaceholderListener(bool loopbackOnly) : ISuperDropListenerHost
{
    private TcpListener? listener;
    private CancellationTokenSource? stop;

    public int Port => listener is null ? 0 : ((IPEndPoint)listener.LocalEndpoint).Port;
    public bool WillAskFirewall => !loopbackOnly;

    public Task StartAsync()
    {
        if (listener is not null) return Task.CompletedTask;
        var address = loopbackOnly ? IPAddress.Loopback : IPAddress.Any;
        TcpListener? made = null;
        if (!loopbackOnly)
        {
            try { made = new TcpListener(address, SuperDropTypedAddress.DefaultPort); made.Start(); }
            catch (SocketException) { made = null; }
        }
        if (made is null) { made = new TcpListener(address, 0); made.Start(); }
        listener = made;
        stop = new CancellationTokenSource();
        _ = Task.Run(() => AcceptAsync(made, stop.Token));
        return Task.CompletedTask;
    }

    private static async Task AcceptAsync(TcpListener from, CancellationToken cancel)
    {
        while (!cancel.IsCancellationRequested)
        {
            try
            {
                using var client = await from.AcceptTcpClientAsync(cancel);
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException or SocketException or InvalidOperationException) { return; }
        }
    }

    public Task StopAsync()
    {
        stop?.Cancel();
        listener?.Stop();
        listener = null;
        return Task.CompletedTask;
    }
}

/// <summary>What the connections of this PC are, for §16.5: each with its fingerprint and Windows' category.</summary>
public interface ISuperDropNetworks
{
    IReadOnlyList<SuperDropWindowsLink> Read();
    /// <summary>"offline" text for the test state: what the source stands in as.</summary>
    string Describe();
}

/// <summary>
/// <b>Only with <c>SE_E2E=1</c></b>: the networks are what <c>SE_SUPERDROP_NETWORK_ID</c> says (<see cref="SuperDropFakeNetworks"/>), or what the file
/// <c>&lt;user data&gt;\superdrop\e2e-network-id</c> says once it exists (an empty file is a connection that cannot be told).
/// </summary>
public sealed class SuperDropFakeNetworkSource(string userData, string? fromEnvironment, int delayMilliseconds = 0) : ISuperDropNetworks
{
    private string? Text()
    {
        var file = Path.Combine(userData, "superdrop", "e2e-network-id");
        try { if (File.Exists(file)) return File.ReadAllText(file); } catch (IOException) { }
        return fromEnvironment;
    }

    /// <summary>A read that takes a while (<c>SE_SUPERDROP_NETWORK_DELAY_MS</c>, e2e only): what a slow gateway look-up does, so a test can see the UI keeps answering.</summary>
    public IReadOnlyList<SuperDropWindowsLink> Read()
    {
        if (delayMilliseconds > 0) Thread.Sleep(delayMilliseconds);
        return SuperDropFakeNetworks.Parse(Text());
    }
    public string Describe() => Text() ?? SuperDropFakeNetworks.Default;
}

/// <summary>The real source of networks: the platform lane's probes (virtual adapters ignored, category from the Network List Manager). Kept as a thin type so nothing that names it breaks.</summary>
public sealed class SuperDropWindowsNetworks : ISuperDropNetworks
{
    public string Describe() => "windows";

    public IReadOnlyList<SuperDropWindowsLink> Read() => SuperDropProbes.ReadLinks();

    /// <summary>The IPv4 addresses another computer can use to reach this one (never loopback, tunnels or virtual switches).</summary>
    public static IReadOnlyList<string> LocalAddresses() => SuperDropAdapters.LanAddresses(SuperDropAdapters.Read());
}
