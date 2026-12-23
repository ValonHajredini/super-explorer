using SuperExplorer.Core.SuperDrop;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using WinRadio = Windows.Devices.Radios.Radio;
using RadioState = Windows.Devices.Radios.RadioState;

namespace SuperExplorer.Shell.SuperDrop.Radio;

/// <summary>
/// The real radio on Windows (§20.2, §20.1), made only when the person turned the Bluetooth switch on (the caller creates it) and never under <c>SE_E2E=1</c>.
/// <list type="bullet">
/// <item>Advertising: a <see cref="GattServiceProvider"/> whose service UUID is the 16 bytes of §20.2 (<c>BluetoothLEAdvertisementPublisher</c> refuses service UUIDs, so it cannot be used).
/// The UUID is built big-endian: <c>new Guid(bytes, bigEndian: true)</c> prints as the same 128-bit value the Mac advertises (the .NET <c>Guid(byte[])</c> would swap three fields).</item>
/// <item>Listening: a <see cref="BluetoothLEAdvertisementWatcher"/> with no filter; every service UUID of every advertisement is read back big-endian and kept when it starts with the magic.</item>
/// </list>
/// The link service of §21.1 is <see cref="SuperDropGattLinkService"/>, owned here so it exists only while this radio advertises. <b>Callbacks arrive on WinRT threads.</b>
/// <b>Never run by a test.</b> Only the opt-in smoke check (<see cref="SuperDropRealBluetoothSmoke"/>) touches it.
/// </summary>
public sealed class SuperDropWinBluetoothRadio : ISuperDropLinkRadio, IDisposable
{
    public Action<byte[], int>? OnHeard { get; set; }
    public Action<SuperDropRadioState>? OnState { get; set; }
    public Action<ISuperDropRadioLink>? OnIncomingLink { get; set; }
    public SuperDropRadioState State { get; private set; } = SuperDropRadioState.Unknown;
    public bool AdvertisingFailed { get; private set; }

    private readonly SuperDropRadioCounters _counters;
    private readonly object _gate = new();
    private BluetoothLEAdvertisementWatcher? _watcher;
    private GattServiceProvider? _tokenProvider;
    private SuperDropGattLinkService? _links;
    private byte[]? _wanted;
    private bool _listening;
    private WinRadio? _radio;
    private bool _stopped;
    private int _generation;
    private readonly List<(byte[] Bytes, ulong Address, DateTimeOffset At)> _heard = [];

    public SuperDropWinBluetoothRadio(SuperDropRadioCounters counters)
    {
        _counters = counters;
        _watcher = new BluetoothLEAdvertisementWatcher { ScanningMode = BluetoothLEScanningMode.Active };
        counters.NoteObjectMade();
        _watcher.Received += OnReceived;
        _ = ReadStateAsync();
    }

    /// <summary>Is there an adapter that can do low energy, is its radio on? Reads only; asks Windows nothing that raises a prompt.</summary>
    private async Task ReadStateAsync()
    {
        var state = SuperDropRadioState.Unknown;
        try
        {
            var adapter = await BluetoothAdapter.GetDefaultAsync();
            if (adapter is null || !adapter.IsLowEnergySupported) state = SuperDropRadioState.Unsupported;
            else
            {
                var radio = await adapter.GetRadioAsync();
                if (radio is null) state = SuperDropRadioState.Unsupported;
                else
                {
                    lock (_gate)
                    {
                        _radio = radio;
                        radio.StateChanged += OnRadioChanged;
                    }
                    state = Map(radio.State);
                }
            }
        }
        catch (Exception e) when (e is UnauthorizedAccessException) { state = SuperDropRadioState.Unauthorized; }
        catch (Exception) { state = SuperDropRadioState.Unknown; }
        Update(state);
    }

    private static SuperDropRadioState Map(RadioState s) => s switch
    {
        RadioState.On => SuperDropRadioState.Ready, RadioState.Off => SuperDropRadioState.Off, RadioState.Disabled => SuperDropRadioState.Unauthorized, _ => SuperDropRadioState.Unknown,
    };

    private void OnRadioChanged(WinRadio sender, object args) => Update(Map(sender.State));

    private void Update(SuperDropRadioState state)
    {
        Action<SuperDropRadioState>? callback;
        lock (_gate)
        {
            if (_stopped || state == State) return;
            State = state;
            callback = OnState;
        }
        callback?.Invoke(state);
        ApplyAdvertisement();
        ApplyListening();
    }

    public void SetAdvertisement(byte[]? bytes)
    {
        lock (_gate) _wanted = bytes is null ? null : (byte[])bytes.Clone();
        ApplyAdvertisement();
    }

    private void ApplyAdvertisement()
    {
        byte[]? wanted;
        int generation;
        lock (_gate)
        {
            if (_stopped) return;
            wanted = _wanted;
            generation = ++_generation;
        }
        _ = ApplyAdvertisementAsync(wanted, generation);
    }

    private async Task ApplyAdvertisementAsync(byte[]? wanted, int generation)
    {
        try
        {
            GattServiceProvider? old;
            SuperDropGattLinkService? oldLinks;
            lock (_gate) { old = _tokenProvider; _tokenProvider = null; oldLinks = wanted is null || State != SuperDropRadioState.Ready ? _links : null; if (oldLinks is not null) _links = null; }
            if (old is not null) { try { old.StopAdvertising(); } catch (Exception) { } }
            // §21.1: the link service exists only while this computer advertises
            oldLinks?.Dispose();
            if (wanted is null || wanted.Length != SuperDropSignal.AdvertisementBytes || State != SuperDropRadioState.Ready) return;
            var links = new SuperDropGattLinkService(_counters, link => OnIncomingLink?.Invoke(link));
            lock (_gate) _links ??= links;
            if (!ReferenceEquals(_links, links)) links.Dispose();
            else await links.StartAsync();
            var created = await GattServiceProvider.CreateAsync(new Guid(wanted, bigEndian: true));
            _counters.NoteObjectMade();
            if (created.Error != BluetoothError.Success) return;
            var provider = created.ServiceProvider;
            bool current;
            lock (_gate) { current = generation == _generation && !_stopped; if (current) _tokenProvider = provider; }
            if (!current) return;
            provider.StartAdvertising(new GattServiceProviderAdvertisingParameters { IsDiscoverable = true, IsConnectable = false });
            _counters.NoteAdvertisementStarted();
            await Task.Delay(700);
            var failed = provider.AdvertisementStatus is not (GattServiceProviderAdvertisementStatus.Started or GattServiceProviderAdvertisementStatus.StartedWithoutAllAdvertisementData);
            if (failed != AdvertisingFailed) { AdvertisingFailed = failed; OnState?.Invoke(State); }
        }
        catch (Exception) { /* a radio that cannot advertise says so through State; the feature then only listens */ }
    }

    public void SetListening(bool on)
    {
        lock (_gate) _listening = on;
        ApplyListening();
    }

    private void ApplyListening()
    {
        BluetoothLEAdvertisementWatcher? watcher;
        bool listening;
        lock (_gate) { watcher = _watcher; listening = _listening && State == SuperDropRadioState.Ready && !_stopped; }
        if (watcher is null) return;
        try
        {
            var running = watcher.Status == BluetoothLEAdvertisementWatcherStatus.Started;
            if (listening && !running) { watcher.Start(); _counters.NoteScanStarted(); }
            else if (!listening && running) watcher.Stop();
        }
        catch (Exception) { }
    }

    private void OnReceived(BluetoothLEAdvertisementWatcher sender, BluetoothLEAdvertisementReceivedEventArgs args)
    {
        foreach (var uuid in args.Advertisement.ServiceUuids)
        {
            var bytes = uuid.ToByteArray(bigEndian: true);
            if (!SuperDropSignal.IsSignal(bytes)) continue;
            var now = DateTimeOffset.UtcNow;
            lock (_gate)
            {
                _heard.RemoveAll(h => h.Address == args.BluetoothAddress || (now - h.At).TotalSeconds > 10);
                _heard.Add((bytes, args.BluetoothAddress, now));
                if (_heard.Count > 32) _heard.RemoveAt(0);
            }
            OnHeard?.Invoke(bytes, args.RawSignalStrengthInDBm);
        }
    }

    public async Task<ISuperDropRadioLink?> ConnectAsync(Func<byte[], bool> matches, CancellationToken cancel = default)
    {
        ulong? address;
        lock (_gate) address = _heard.LastOrDefault(h => matches(h.Bytes)) is { Bytes: not null } h ? h.Address : null;
        if (address is null || State != SuperDropRadioState.Ready) return null;
        return await SuperDropGattLink.ConnectAsync(address.Value, _counters, cancel);
    }

    public void Stop()
    {
        BluetoothLEAdvertisementWatcher? watcher;
        GattServiceProvider? provider;
        SuperDropGattLinkService? links;
        WinRadio? radio;
        lock (_gate)
        {
            if (_stopped) return;
            _stopped = true;
            watcher = _watcher; _watcher = null;
            provider = _tokenProvider; _tokenProvider = null;
            links = _links; _links = null;
            radio = _radio; _radio = null;
            OnHeard = null; OnState = null; OnIncomingLink = null;
        }
        try { if (watcher is not null) { watcher.Received -= OnReceived; if (watcher.Status == BluetoothLEAdvertisementWatcherStatus.Started) watcher.Stop(); } } catch (Exception) { }
        try { provider?.StopAdvertising(); } catch (Exception) { }
        links?.Dispose();
        if (radio is not null) radio.StateChanged -= OnRadioChanged;
    }

    public void Dispose() => Stop();
}
