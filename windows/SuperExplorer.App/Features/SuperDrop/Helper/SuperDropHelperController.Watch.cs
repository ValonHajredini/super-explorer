using System.Text.Json;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Helper;
using SuperExplorer.Shell.SuperDrop.Radio;

namespace SuperExplorer.App.Features.SuperDrop.Helper;

// w_59 (NB15): the Bluetooth watch, the signal window and the cache of what the helper saw. The watch lives only while BOTH switches are on; with either off
// the window and the cache are deleted. It reads ONLY signal-window.json: nothing in this folder names the signal key file or its store (a source-scan test says so).
internal sealed partial class SuperDropHelperController
{
    private HelperWatch? watch;

    private string SuperDropFolder => Path.Combine(userData, "superdrop");

    partial void LookAtWhatTheWatchNeeds(bool switchOn, bool appRunning)
    {
        var bluetooth = SuperDropBluetoothSwitch.IsOn(files);
        if (!(switchOn && bluetooth)) { EndWatch(deleteCache: true); return; }
        watch ??= new HelperWatch(this);
        watch.Look(announcing: network == NetworkState.Announcing, radioWanted: SuperDropBackgroundWatch.UsesRadio(true, true, appRunning, asleep));
    }

    /// <summary>The helper is going quiet (the app is back): the radio goes first, the cache is written, then the caller lets go of the lock.</summary>
    partial void QuietTheWatch() => watch?.StopRadio(writeCache: true);

    partial void AttachNetwork(ISuperDropTransport t) => watch?.Browse(t);

    partial void FinishWatch() => EndWatch(deleteCache: false);

    private void EndWatch(bool deleteCache)
    {
        var w = watch;
        watch = null;
        w?.Dispose();
        if (deleteCache) HelperWatch.DeleteFiles(SuperDropFolder);
    }

    private partial object? WatchState() => watch?.State() ?? new { running = false, radio = (string?)null, window = "none", listening = false, bursts = 0, strangers = 0 };

    private partial object? TestCommandOfTheWatch(string command, JsonElement request)
    {
        if (command == "sleep")
        {
            asleep = request.GetProperty("asleep").GetBoolean();
            LookNow();
            return new { asleep };
        }
        return null;
    }

    /// <summary>Sleeping PCs have no radio: Windows tells us (a test says it through the pipe).</summary>
    internal void SetAsleep(bool value) { asleep = value; LookNow(); }

    private sealed class HelperWatch : IDisposable
    {
        private readonly SuperDropHelperController c;
        private readonly string windowPath, cachePath;
        private readonly SuperDropRadioCounters counters = new();
        private readonly SuperDropBackgroundWatch.DutyCycle duty;
        private readonly double anchor = Now();
        private readonly Dictionary<string, SuperDropHelperCacheEntry> entries = new(StringComparer.Ordinal);
        private readonly Dictionary<string, SuperDropRanging.PairFilter> filters = new(StringComparer.Ordinal);
        private readonly HashSet<ulong> strangers = [];
        private readonly object gate = new();
        private ISuperDropRadio? radio;
        private SuperDropSignalWindow? window;
        private SuperDropSignalWindow.Unusable? noBluetooth = SuperDropSignalWindow.Unusable.Missing;
        private DateTime windowStamp = DateTime.MinValue;
        private byte[]? advertised;
        private bool listening, dirty;
        private Timer? timer;
        private ISuperDropTransport? browsing;
        private double lastWrite;
        private int bursts, windowReads, cacheWrites, heard, resolved;
        private bool stopped;

        public HelperWatch(SuperDropHelperController controller)
        {
            c = controller;
            windowPath = Path.Combine(c.SuperDropFolder, SuperDropSignalWindow.FileName);
            cachePath = Path.Combine(c.SuperDropFolder, SuperDropHelperCache.FileName);
            duty = SuperDropBackgroundWatch.DutyCycle.FromSeam(c.e2e ? Environment.GetEnvironmentVariable("SE_SUPERDROP_BT_DUTY_MS") : null);
        }

        private static double Now() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;

        public static void DeleteFiles(string folder)
        {
            foreach (var name in new[] { SuperDropSignalWindow.FileName, SuperDropHelperCache.FileName })
                try { var p = Path.Combine(folder, name); if (File.Exists(p)) File.Delete(p); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }

        public void Look(bool announcing, bool radioWanted)
        {
            if (stopped) return;
            ReadWindow();
            if (radioWanted && window is not null && noBluetooth is null) StartRadio();
            else StopRadio(writeCache: true);
            var current = c.transport;
            if (announcing && browsing is null && current is not null) Browse(current);
            FlushCache();
        }

        public void Browse(ISuperDropTransport transport)
        {
            if (stopped || ReferenceEquals(browsing, transport)) return;
            browsing = transport;
            transport.Found += OnFound;
            try { transport.StartBrowsing(); } catch (Exception e) when (e is IOException or InvalidOperationException) { }
        }

        private void OnFound(SuperDropFoundService found)
        {
            var me = c.identity;
            if (SuperDropHello.Decode(found.Txt).Hello is not { } hello || me is null || hello.Id == me.Id) return;
            var book = c.trust.Book();
            if (!book.IsTrusted(hello.Id) || book.IsBlocked(hello.Id)) return;
            lock (gate)
            {
                var id = hello.Id.Text;
                entries.TryGetValue(id, out var before);
                entries[id] = new SuperDropHelperCacheEntry(id, hello.Name, hello.OS.Token, hello.Model, hello.Colour, SuperDropCacheSource.Network, Now(), null,
                    before?.Metres, before?.Samples ?? 0, true);
                dirty = true;
            }
        }

        private void ReadWindow()
        {
            DateTime stamp;
            try { stamp = File.Exists(windowPath) ? File.GetLastWriteTimeUtc(windowPath) : DateTime.MinValue; } catch (IOException) { stamp = DateTime.MinValue; }
            if (stamp == windowStamp && window is not null && noBluetooth is null && window.StateAt(Now()) is null) return;
            if (stamp == windowStamp && window is null && stamp == DateTime.MinValue) { noBluetooth = SuperDropSignalWindow.Unusable.Missing; return; }
            windowStamp = stamp;
            windowReads++;
            var read = SuperDropSignalWindow.Parse(SuperDropRadioFiles.ReadOwned(windowPath, SuperDropSignalWindow.MaxBytes));
            switch (read)
            {
                case SuperDropSignalWindow.ReadResult.Window ok:
                    window = ok.Value;
                    noBluetooth = window.StateAt(Now());
                    break;
                case SuperDropSignalWindow.ReadResult.Bad bad:
                    window = null;
                    noBluetooth = bad.Why;
                    break;
            }
            if (noBluetooth is not null) { window = noBluetooth == SuperDropSignalWindow.Unusable.UsedUp ? window : null; }
            dirty = true;
        }

        private void StartRadio()
        {
            if (radio is not null) return;
            try
            {
                radio = c.e2e
                    ? new SuperDropFolderRadio(SuperDropRadioEnvironment.Read(Environment.GetEnvironmentVariable), counters)
                    : new SuperDropWinBluetoothRadio(counters);
            }
            catch (Exception e) when (e is InvalidOperationException or IOException or System.Runtime.InteropServices.COMException or PlatformNotSupportedException) { radio = null; return; }
            radio.OnHeard = OnHeard;
            timer = new Timer(_ => Tick(), null, TimeSpan.Zero, TimeSpan.FromMilliseconds(250));
        }

        public void StopRadio(bool writeCache)
        {
            Timer? t;
            ISuperDropRadio? r;
            lock (gate) { t = timer; timer = null; r = radio; radio = null; advertised = null; listening = false; }
            t?.Dispose();
            if (r is not null)
            {
                try { r.SetListening(false); r.SetAdvertisement(null); r.Stop(); } catch (Exception e) when (e is InvalidOperationException or IOException) { }
                (r as IDisposable)?.Dispose();
            }
            if (writeCache) FlushCache(force: true);
        }

        private void Tick()
        {
            try
            {
                ISuperDropRadio? r;
                lock (gate) r = radio;
                if (r is null || stopped) return;
                var now = Now();
                if (window is null || window.StateAt(now) is not null) { noBluetooth = window?.StateAt(now) ?? noBluetooth; r.SetAdvertisement(null); r.SetListening(false); return; }
                var plan = duty.PlanAt(now, anchor);
                var wanted = c.mode.Wire() is null ? null : window.Advertisement(now); // "Nobody" says nothing into the air
                if (!SameBytes(wanted, advertised)) { r.SetAdvertisement(wanted); advertised = wanted; }
                if (plan.Listen != listening)
                {
                    listening = plan.Listen;
                    r.SetListening(plan.Listen);
                    if (plan.Listen) { bursts++; }
                }
            }
            catch (Exception e) when (e is InvalidOperationException or IOException or ObjectDisposedException) { }
        }

        private static bool SameBytes(byte[]? a, byte[]? b) => a is null ? b is null : b is not null && a.AsSpan().SequenceEqual(b);

        private void OnHeard(byte[] bytes, int rssi)
        {
            var now = Now();
            heard++;
            var w = window;
            if (w is null || !SuperDropSignal.IsSignal(bytes)) return;
            if (w.Resolve(now, bytes) is not { } id)
            {
                lock (gate) { if (strangers.Count < 4096) strangers.Add(BitConverter.ToUInt64(System.Security.Cryptography.SHA256.HashData(bytes), 0)); } // a stranger is counted by a hash, never kept
                return;
            }
            var book = c.trust.Book();
            if (!SuperDropId.TryParse(id, out var sid) || !book.IsTrusted(sid) || book.IsBlocked(sid)) return;
            var entry = book.TrustedEntry(sid);
            var seen = SuperDropArrangementBook.FromJson(c.files.Read("superdrop-arrangement")).Entry(sid);
            lock (gate)
            {
                resolved++;
                if (!filters.TryGetValue(id, out var filter)) filters[id] = filter = new SuperDropRanging.PairFilter();
                var step = filter.Add(rssi);
                entries.TryGetValue(id, out var before);
                var os = before?.Os ?? seen?.OS;
                if (os is null) return; // a computer whose kind nobody knows cannot be drawn
                var name = entry is { Name.Length: > 0 } ? entry.Name : before?.Name ?? SuperDropName.Fallback(sid);
                entries[id] = new SuperDropHelperCacheEntry(id, name, os, before?.Model ?? seen?.Model, before?.Colour, before?.Source ?? SuperDropCacheSource.Bluetooth, now,
                    before?.Road, step.Filtered ?? step.Median ?? step.Distance ?? before?.Metres, filter.Samples, true);
                dirty = true;
            }
        }

        private void FlushCache(bool force = false)
        {
            SuperDropHelperCache snapshot;
            var now = Now();
            lock (gate)
            {
                if (!dirty && !force) return;
                if (!force && now - lastWrite < 1.0) return;
                lastWrite = now;
                dirty = false;
                snapshot = new SuperDropHelperCache { Written = now, Entries = entries.Values.ToList(), NoBluetooth = noBluetooth?.ToString() };
            }
            try { SuperDropRadioFiles.WriteOwnerOnly(cachePath, snapshot.Normalized(now).Encode()); cacheWrites++; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }

        public object State()
        {
            lock (gate)
                return new
                {
                    running = !stopped, window = noBluetooth is null ? "usable" : noBluetooth.ToString(), windowReads, radio = radio?.GetType().Name, listening, bursts,
                    objectsCreated = counters.ObjectsCreated, advertisementsStarted = counters.AdvertisementsStarted, scansStarted = counters.ScansStarted,
                    advertised = advertised is null ? null : SuperDropRadioBytes.Hex(advertised), heard, resolved, strangers = strangers.Count, cacheWrites,
                    cacheEntries = entries.Values.Select(e => new { id = e.Id, name = e.Name, source = e.Source.ToString().ToLowerInvariant(), seen = e.Seen, metres = e.Metres }),
                    dutyBurst = duty.Burst, dutyPeriod = duty.Period,
                };
        }

        public void Dispose()
        {
            if (stopped) return;
            stopped = true;
            if (browsing is not null) browsing.Found -= OnFound;
            StopRadio(writeCache: true);
        }
    }

    partial void QuietTheWatch();
    partial void AttachNetwork(ISuperDropTransport t);
}
