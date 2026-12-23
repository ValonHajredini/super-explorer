using SuperExplorer.Core.SuperDrop;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using WinRadio = Windows.Devices.Radios.Radio;

namespace SuperExplorer.Shell.SuperDrop.Radio;

/// <summary>
/// The only place that decides stand-in or real. <b>Every object is made when this is called, never before</b>: the near lane calls <see cref="CreateRadio"/> when the person
/// turns the Bluetooth switch on, and the Wi-Fi sheet calls <see cref="CreateWifi"/> when it opens. Under <c>SE_E2E=1</c> the stand-ins are returned and nothing real is touched.
/// </summary>
public static class SuperDropRadios
{
    public static ISuperDropLinkRadio CreateRadio(Func<string, string?> environment, SuperDropRadioCounters counters)
    {
        var seam = SuperDropRadioEnvironment.Read(environment);
        return environment("SE_E2E") == "1" ? new SuperDropFolderRadio(seam, counters) : new SuperDropWinBluetoothRadio(counters);
    }

    public static ISuperDropWifiPlatform CreateWifi(Func<string, string?> environment, string userData) =>
        environment("SE_E2E") == "1" ? new SuperDropFolderWifi(userData, SuperDropRadioEnvironment.Read(environment).WifiDirectory) : new SuperDropWindowsWifi();

    public static ISuperDropWifiRemember CreateRemember(Func<string, string?> environment, string userData) =>
        environment("SE_E2E") == "1" ? new SuperDropFakeWifiRemember(userData) : new SuperDropCredentialManager();
}

/// <summary>What the opt-in smoke check saw. Plain words and numbers; never a token, a key or a name of a nearby device.</summary>
public sealed class SuperDropBluetoothSmokeReport
{
    public List<string> Lines { get; } = [];
    public bool AdapterFound { get; set; }
    public bool Advertised { get; set; }
    public override string ToString() => string.Join(Environment.NewLine, Lines);
}

/// <summary>
/// The one real Bluetooth check (opt-in, <c>SE_REAL_BLUETOOTH=1</c>): what the adapter says it can do, whether a <see cref="GattServiceProvider"/> with a random §20.2 UUID can
/// advertise, and what a <see cref="BluetoothLEAdvertisementWatcher"/> sees in a few seconds. It runs for at most ten seconds, advertises a RANDOM token (never the owner's key),
/// touches no Wi-Fi and connects to nothing.
/// </summary>
public static class SuperDropRealBluetoothSmoke
{
    public static async Task<SuperDropBluetoothSmokeReport> RunAsync(TimeSpan duration)
    {
        var report = new SuperDropBluetoothSmokeReport();
        void Say(string line) => report.Lines.Add(line);
        duration = duration > TimeSpan.FromSeconds(10) ? TimeSpan.FromSeconds(10) : duration;
        var adapter = await BluetoothAdapter.GetDefaultAsync();
        report.AdapterFound = adapter is not null;
        if (adapter is null) { Say("No default Bluetooth adapter."); return report; }
        Say($"Adapter: low energy supported {adapter.IsLowEnergySupported}, central role {adapter.IsCentralRoleSupported}, peripheral role {adapter.IsPeripheralRoleSupported}, "
            + $"advertisement offload {adapter.IsAdvertisementOffloadSupported}.");
        Say($"Adapter: classic supported {adapter.IsClassicSupported}, secure connections {adapter.AreLowEnergySecureConnectionsSupported}.");
        var radio = await adapter.GetRadioAsync();
        Say($"Radio: {(radio is null ? "none" : radio.State.ToString())}.");
        if (!adapter.IsLowEnergySupported || radio is null || radio.State != Windows.Devices.Radios.RadioState.On) return report;

        var token = System.Security.Cryptography.RandomNumberGenerator.GetBytes(SuperDropSignal.AdvertisedTokenBytes);
        var advertisement = SuperDropRadioBytes.Join(SuperDropSignal.Magic, token);
        var uuid = new Guid(advertisement, bigEndian: true);
        var watcher = new BluetoothLEAdvertisementWatcher { ScanningMode = BluetoothLEScanningMode.Active };
        var anyUuid = 0;
        var anySignal = 0;
        var ownHeard = 0;
        var total = 0;
        watcher.Received += (_, args) =>
        {
            total++;
            foreach (var g in args.Advertisement.ServiceUuids)
            {
                anyUuid++;
                var bytes = g.ToByteArray(bigEndian: true);
                if (!SuperDropSignal.IsSignal(bytes)) continue;
                anySignal++;
                if (bytes.AsSpan().SequenceEqual(advertisement)) ownHeard++;
            }
        };
        GattServiceProvider? provider = null;
        try
        {
            var created = await GattServiceProvider.CreateAsync(uuid);
            Say($"GattServiceProvider.CreateAsync with the 16-byte service UUID: {created.Error}.");
            if (created.Error == BluetoothError.Success)
            {
                provider = created.ServiceProvider;
                try
                {
                    provider.StartAdvertising(new GattServiceProviderAdvertisingParameters { IsDiscoverable = true, IsConnectable = false });
                    await Task.Delay(500);
                    report.Advertised = provider.AdvertisementStatus == GattServiceProviderAdvertisementStatus.Started;
                    Say($"StartAdvertising: status {provider.AdvertisementStatus}.");
                }
                catch (Exception e) { Say($"StartAdvertising threw {e.GetType().Name} (0x{e.HResult:x8})."); }
            }
            watcher.Start();
            await Task.Delay(duration);
            Say($"Watcher: status {watcher.Status}; {total} advertisements in {duration.TotalSeconds:0} s, {anyUuid} service UUIDs, {anySignal} that start with the Super Drop magic, own token heard {ownHeard} times.");
        }
        catch (Exception e) { Say($"The check stopped: {e.GetType().Name} (0x{e.HResult:x8})."); }
        finally
        {
            try { if (watcher.Status == BluetoothLEAdvertisementWatcherStatus.Started) watcher.Stop(); } catch (Exception) { }
            try { provider?.StopAdvertising(); } catch (Exception) { }
        }
        return report;
    }
}
