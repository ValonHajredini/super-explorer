using SuperExplorer.Core.SuperDrop;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Storage.Streams;

namespace SuperExplorer.Shell.SuperDrop.Radio;

/// <summary>
/// §21.1.3 on Windows: GATT carries bytes and nothing else. The service <c>5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D14</c> has a characteristic <c>…0D15</c> (write with response, written by the initiator)
/// and <c>…0D16</c> (notify, notified by the responder). Neither asks for encryption and nothing needs system pairing: the share channel's own sealing is the protection.
/// <b>Written against the Windows SDK and never run on a development PC</b> (a run raises the Bluetooth question and needs a second computer): a hand check on two spare PCs.
/// </summary>
public static class SuperDropGattIds
{
    public static readonly Guid Service = new("5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D14");
    public static readonly Guid Write = new("5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D15");
    public static readonly Guid Notify = new("5D7C0E42-9A1B-4E55-8B3C-7E5F1A2B0D16");
    /// <summary>A piece is never more than the negotiated length; 20 bytes if nothing is known (§21.1.3). The frame reader reassembles by length, so pieces have no meaning.</summary>
    public const int FloorPiece = 20;

    internal static byte[] Bytes(IBuffer buffer)
    {
        var bytes = new byte[buffer.Length];
        using var reader = DataReader.FromBuffer(buffer);
        reader.ReadBytes(bytes);
        return bytes;
    }

    internal static IBuffer Buffer(ReadOnlySpan<byte> bytes)
    {
        using var writer = new DataWriter();
        writer.WriteBytes(bytes.ToArray());
        return writer.DetachBuffer();
    }
}

/// <summary>The responder: the link service, published only while this computer advertises. One link at a time is the share center's business (§21.1.6); this only turns writes into a link.</summary>
public sealed class SuperDropGattLinkService : IDisposable
{
    private readonly SuperDropRadioCounters _counters;
    private readonly Action<ISuperDropRadioLink> _incoming;
    private GattServiceProvider? _provider;
    private GattLocalCharacteristic? _notify;
    private readonly Dictionary<string, SuperDropGattPeripheralLink> _links = new();
    private readonly object _gate = new();
    private bool _disposed;

    public SuperDropGattLinkService(SuperDropRadioCounters counters, Action<ISuperDropRadioLink> incoming)
    {
        _counters = counters;
        _incoming = incoming;
    }

    public async Task StartAsync()
    {
        var created = await GattServiceProvider.CreateAsync(SuperDropGattIds.Service);
        _counters.NoteObjectMade();
        if (created.Error != BluetoothError.Success) return;
        var provider = created.ServiceProvider;
        var write = await provider.Service.CreateCharacteristicAsync(SuperDropGattIds.Write, new GattLocalCharacteristicParameters
        {
            CharacteristicProperties = GattCharacteristicProperties.Write,
            WriteProtectionLevel = GattProtectionLevel.Plain,
        });
        var notify = await provider.Service.CreateCharacteristicAsync(SuperDropGattIds.Notify, new GattLocalCharacteristicParameters
        {
            CharacteristicProperties = GattCharacteristicProperties.Notify,
            ReadProtectionLevel = GattProtectionLevel.Plain,
        });
        if (write.Error != BluetoothError.Success || notify.Error != BluetoothError.Success) return;
        write.Characteristic.WriteRequested += OnWrite;
        notify.Characteristic.SubscribedClientsChanged += OnSubscribers;
        lock (_gate)
        {
            if (_disposed) return;
            _provider = provider;
            _notify = notify.Characteristic;
        }
        // connectable, not discoverable: the token service is what is advertised; a central that wants a link finds this one after it connects
        provider.StartAdvertising(new GattServiceProviderAdvertisingParameters { IsDiscoverable = false, IsConnectable = true });
    }

    private SuperDropGattPeripheralLink Link(GattSession session)
    {
        var key = session.DeviceId.Id;
        SuperDropGattPeripheralLink? link;
        var made = false;
        lock (_gate)
        {
            if (!_links.TryGetValue(key, out link))
            {
                link = new SuperDropGattPeripheralLink(this, key, session);
                _links[key] = link;
                made = true;
            }
        }
        if (made)
        {
            session.SessionStatusChanged += (s, e) => { if (e.Status == GattSessionStatus.Closed) link.Remote(); };
            _incoming(link);
        }
        return link;
    }

    private async void OnWrite(GattLocalCharacteristic sender, GattWriteRequestedEventArgs args)
    {
        var deferral = args.GetDeferral();
        try
        {
            var request = await args.GetRequestAsync();
            if (request is null) return;
            var bytes = SuperDropGattIds.Bytes(request.Value);
            if (request.Option == GattWriteOption.WriteWithResponse) request.Respond();
            Link(args.Session).Receive(bytes);
        }
        catch (Exception) { }
        finally { deferral.Complete(); }
    }

    private void OnSubscribers(GattLocalCharacteristic sender, object args)
    {
        foreach (var client in sender.SubscribedClients) Link(client.Session);
    }

    internal async Task NotifyAsync(GattSession session, byte[] data)
    {
        GattLocalCharacteristic? notify;
        lock (_gate) notify = _notify;
        if (notify is null) return;
        var client = notify.SubscribedClients.FirstOrDefault(c => c.Session.DeviceId.Id == session.DeviceId.Id);
        if (client is null) return;
        var piece = Math.Max(SuperDropGattIds.FloorPiece, (int)client.MaxNotificationSize);
        for (var at = 0; at < data.Length; at += piece)
        {
            var chunk = data.AsSpan(at, Math.Min(piece, data.Length - at));
            await notify.NotifyValueAsync(SuperDropGattIds.Buffer(chunk), client);
        }
    }

    internal void Forget(string key) { lock (_gate) _links.Remove(key); }

    public void Dispose()
    {
        List<SuperDropGattPeripheralLink> links;
        GattServiceProvider? provider;
        lock (_gate)
        {
            if (_disposed) return;
            _disposed = true;
            links = _links.Values.ToList();
            _links.Clear();
            provider = _provider;
            _provider = null;
            _notify = null;
        }
        foreach (var link in links) link.Remote();
        try { provider?.StopAdvertising(); } catch (Exception) { }
    }
}

/// <summary>A link on the responder's side: bytes arrive as writes and leave as notifications.</summary>
public sealed class SuperDropGattPeripheralLink : ISuperDropRadioLink
{
    public Action<byte[]>? OnData { get; set; }
    public Action? OnClosed { get; set; }
    private readonly SuperDropGattLinkService _service;
    private readonly string _key;
    private readonly GattSession _session;
    private bool _closed;
    private readonly SemaphoreSlim _sendGate = new(1, 1);

    internal SuperDropGattPeripheralLink(SuperDropGattLinkService service, string key, GattSession session)
    {
        _service = service; _key = key; _session = session;
    }

    internal void Receive(byte[] bytes) { if (!_closed) OnData?.Invoke(bytes); }

    public async void Send(byte[] data)
    {
        if (_closed) return;
        await _sendGate.WaitAsync();
        try { await _service.NotifyAsync(_session, data); }
        catch (Exception) { Remote(); }
        finally { _sendGate.Release(); }
    }

    /// <summary>The other end went away or the service is stopping.</summary>
    internal void Remote()
    {
        if (_closed) return;
        _closed = true;
        _service.Forget(_key);
        var callback = OnClosed;
        OnClosed = null; OnData = null;
        callback?.Invoke();
    }

    public void Close() => Remote();
}

/// <summary>The initiator: connects as a central, discovers the two characteristics, subscribes to the notify one and writes to the other.</summary>
public sealed class SuperDropGattLink : ISuperDropRadioLink
{
    public Action<byte[]>? OnData { get; set; }
    public Action? OnClosed { get; set; }
    private BluetoothLEDevice? _device;
    private GattCharacteristic? _write;
    private GattCharacteristic? _notify;
    private bool _closed;
    private int _piece = SuperDropGattIds.FloorPiece;
    private readonly SemaphoreSlim _sendGate = new(1, 1);

    private SuperDropGattLink() { }

    public static async Task<ISuperDropRadioLink?> ConnectAsync(ulong address, SuperDropRadioCounters counters, CancellationToken cancel)
    {
        var link = new SuperDropGattLink();
        try
        {
            var device = await BluetoothLEDevice.FromBluetoothAddressAsync(address);
            counters.NoteObjectMade();
            if (device is null) return null;
            link._device = device;
            var services = await device.GetGattServicesForUuidAsync(SuperDropGattIds.Service, BluetoothCacheMode.Uncached);
            if (services.Status != GattCommunicationStatus.Success || services.Services.Count == 0) { link.Close(); return null; }
            var service = services.Services[0];
            var write = await service.GetCharacteristicsForUuidAsync(SuperDropGattIds.Write, BluetoothCacheMode.Uncached);
            var notify = await service.GetCharacteristicsForUuidAsync(SuperDropGattIds.Notify, BluetoothCacheMode.Uncached);
            if (write.Characteristics.Count == 0 || notify.Characteristics.Count == 0) { link.Close(); return null; }
            link._write = write.Characteristics[0];
            link._notify = notify.Characteristics[0];
            link._notify.ValueChanged += link.OnValue;
            var subscribed = await link._notify.WriteClientCharacteristicConfigurationDescriptorAsync(GattClientCharacteristicConfigurationDescriptorValue.Notify);
            if (subscribed != GattCommunicationStatus.Success) { link.Close(); return null; }
            using var session = await GattSession.FromDeviceIdAsync(device.BluetoothDeviceId);
            link._piece = Math.Max(SuperDropGattIds.FloorPiece, session.MaxPduSize - 3);
            device.ConnectionStatusChanged += link.OnConnection;
            return link;
        }
        catch (Exception) { link.Close(); return null; }
    }

    private void OnValue(GattCharacteristic sender, GattValueChangedEventArgs args) { if (!_closed) OnData?.Invoke(SuperDropGattIds.Bytes(args.CharacteristicValue)); }

    private void OnConnection(BluetoothLEDevice sender, object args) { if (sender.ConnectionStatus == BluetoothConnectionStatus.Disconnected) Close(); }

    public async void Send(byte[] data)
    {
        if (_closed || _write is null) return;
        await _sendGate.WaitAsync();
        try
        {
            for (var at = 0; at < data.Length && !_closed; at += _piece)
            {
                var result = await _write.WriteValueWithResultAsync(SuperDropGattIds.Buffer(data.AsSpan(at, Math.Min(_piece, data.Length - at))), GattWriteOption.WriteWithResponse);
                if (result.Status != GattCommunicationStatus.Success) { Close(); return; }
            }
        }
        catch (Exception) { Close(); }
        finally { _sendGate.Release(); }
    }

    public void Close()
    {
        if (_closed) return;
        _closed = true;
        try { if (_notify is not null) _notify.ValueChanged -= OnValue; } catch (Exception) { }
        try { _device?.Dispose(); } catch (Exception) { }
        var callback = OnClosed;
        OnClosed = null; OnData = null;
        callback?.Invoke();
    }
}
