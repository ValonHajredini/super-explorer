using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop.Radio;

// NB13 / NB14 (rule book §20, §21) on Windows: the seams the "near" UI lane and the helper lane build on. A real implementation talks to Windows' Bluetooth and
// WLAN; the stand-ins talk to a shared folder (honoured only under SE_E2E=1) and touch nothing real. **Callbacks may arrive on any thread** (a WinRT or timer
// thread): the owner marshals to its own thread.

public enum SuperDropRadioState { Ready, Off, Unauthorized, Unsupported, Unknown }

/// <summary>
/// How many real (or stand-in) radio objects were made and what they were asked to do, so "nothing is made until the person turned the switch on" can be proved
/// (the Mac counts the same three things). One instance per computer's radio user; thread-safe.
/// </summary>
public sealed class SuperDropRadioCounters
{
    private int _objects, _advertisements, _scans;
    public int ObjectsCreated => Volatile.Read(ref _objects);
    public int AdvertisementsStarted => Volatile.Read(ref _advertisements);
    public int ScansStarted => Volatile.Read(ref _scans);
    internal void NoteObjectMade() => Interlocked.Increment(ref _objects);
    internal void NoteAdvertisementStarted() => Interlocked.Increment(ref _advertisements);
    internal void NoteScanStarted() => Interlocked.Increment(ref _scans);
}

/// <summary>What the radio hears is 16-byte service UUIDs that start with the magic (§20.2.2) and their strength; what it sends is one such UUID.</summary>
public interface ISuperDropRadio
{
    /// <summary>An advertisement that carries the magic, and its strength in dBm.</summary>
    Action<byte[], int>? OnHeard { get; set; }
    Action<SuperDropRadioState>? OnState { get; set; }
    SuperDropRadioState State { get; }
    /// <summary>True when advertising was asked for and the adapter did not start it (it still answers and listens): the settings then say this PC only listens. Measured on a PC whose status stayed <c>Created</c>.</summary>
    bool AdvertisingFailed => false;
    /// <summary>16 bytes to advertise, or null to stop advertising.</summary>
    void SetAdvertisement(byte[]? bytes);
    void SetListening(bool on);
    /// <summary>Stop everything and let go of every radio object. The radio is not used again.</summary>
    void Stop();
}

/// <summary>A two-way byte stream to one computer next to this one (§21.1). It carries bytes only: sealing, code and password are the share channel's.</summary>
public interface ISuperDropRadioLink
{
    Action<byte[]>? OnData { get; set; }
    Action? OnClosed { get; set; }
    void Send(byte[] data);
    void Close();
}

/// <summary>A radio that can also carry a link.</summary>
public interface ISuperDropLinkRadio : ISuperDropRadio
{
    /// <summary>Another computer opened a link to this one.</summary>
    Action<ISuperDropRadioLink>? OnIncomingLink { get; set; }
    /// <summary>Open a link to the computer whose advertisement <paramref name="matches"/> (the radio keeps what it heard last); null when it cannot be reached.</summary>
    Task<ISuperDropRadioLink?> ConnectAsync(Func<byte[], bool> matches, CancellationToken cancel = default);
}

public enum SuperDropLocationState { NotDetermined, Allowed, Denied }

/// <summary>The network this PC is on, as far as Windows answers. <see cref="Ssid"/> is null without Location access (or no Wi-Fi connection).</summary>
public sealed record SuperDropCurrentWifi(string? Ssid, SuperDropWifiKind Kind);

/// <summary>What the program asks of the PC about Wi-Fi (§21.8): the name and kind of the network it is on, the Location question, and joining. The real one is never run by a test.</summary>
public interface ISuperDropWifiPlatform
{
    string Name { get; }
    SuperDropLocationState LocationState { get; }
    /// <summary>Raises the Location question when it was never answered. Called only when the person pressed Continue.</summary>
    Task<SuperDropLocationState> RequestLocationAsync();
    SuperDropCurrentWifi? Current();
    /// <summary>Join <paramref name="ssid"/>. Null = joined. Called only after the person pressed Join.</summary>
    Task<SuperDropWifiJoinFailure?> JoinAsync(string ssid, SuperDropWifiSecurity security, SuperDropWifiSecret password);
}

/// <summary>The option "Remember in Credential Manager" of the sharer's sheet (§21.7). Never a file; the password is typed by the person.</summary>
public interface ISuperDropWifiRemember
{
    string Name { get; }
    bool Available { get; }
    /// <summary>Save the password under the network's name. False when it could not be saved.</summary>
    bool Save(string ssid, SuperDropWifiSecret password);
    bool Forget(string ssid);
    IReadOnlyList<string> Names();
}
