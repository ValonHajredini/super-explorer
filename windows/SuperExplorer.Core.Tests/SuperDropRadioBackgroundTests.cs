using System.Text;
using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

/// <summary>NB15 (rule book §22) and the stand-in air of NB13 / NB15, ported from the Mac's tests.</summary>
public class SuperDropRadioBackgroundTests
{
    private const double Now = 1_800_000_000;
    private static string NewId() => SuperDropId.FromPublicKey(SuperDropEcKey.Generate().PublicKey)!.Text;
    private static byte[] Key() => SuperDropSignal.MakeKey();

    [Fact]
    public void TheRadioIsUsedOnlyWhenBothSwitchesAreOnTheAppIsClosedAndThePcIsAwake()
    {
        foreach (var bg in new[] { true, false })
            foreach (var bt in new[] { true, false })
                foreach (var app in new[] { true, false })
                    foreach (var asleep in new[] { true, false })
                        Assert.Equal(bg && bt && !app && !asleep, SuperDropBackgroundWatch.UsesRadio(bg, bt, app, asleep));
    }

    [Fact]
    public void TheDutyCycleListensTwoSecondsInThirty()
    {
        var d = new SuperDropBackgroundWatch.DutyCycle();
        Assert.Equal(2.0, d.Burst);
        Assert.Equal(30.0, d.Period);
        Assert.InRange(d.Share, 0.066, 0.067);
        Assert.True(d.PlanAt(100, 100).Listen);
        Assert.Equal(102, d.PlanAt(100, 100).NextChange);
        Assert.False(d.PlanAt(102, 100).Listen);
        Assert.Equal(130, d.PlanAt(102, 100).NextChange);
        Assert.True(d.PlanAt(131, 100).Listen);
        Assert.True(d.PlanAt(100, 100).Advertise && d.PlanAt(110, 100).Advertise);
        // the seam shortens it; anything else is the real numbers
        Assert.Equal(0.2, SuperDropBackgroundWatch.DutyCycle.FromSeam("200:1000").Burst);
        Assert.Equal(30.0, SuperDropBackgroundWatch.DutyCycle.FromSeam("5000:1000").Period);
        Assert.Equal(30.0, SuperDropBackgroundWatch.DutyCycle.FromSeam("junk").Period);
        Assert.Equal([SuperDropBackgroundWatch.Step.StopAdvertising, SuperDropBackgroundWatch.Step.StopScanning, SuperDropBackgroundWatch.Step.ReleaseLock], SuperDropBackgroundWatch.GoingQuiet);
    }

    [Fact]
    public void TheWindowHoldsTokensNotKeys()
    {
        var own = Key();
        var friend = Key();
        var stranger = Key();
        var a = NewId();
        var b = NewId();
        var held = new Dictionary<string, byte[]> { [a] = friend, [b] = stranger };
        var window = SuperDropSignalWindow.Make(own, held, new HashSet<string> { a }, Now);
        Assert.Equal(SuperDropSignalWindow.EpochCount, window.Own.Count);
        Assert.Equal(["" + a], window.Computers.Keys);
        // it resolves the trusted computer for the epoch before, this one and the next, and nobody else
        var epoch = SuperDropSignal.Epoch(Now);
        foreach (var e in new[] { epoch - 1, epoch, epoch + 1 })
            Assert.Equal(a, window.Resolve(Now, SuperDropSignal.Advertisement(friend, e)));
        Assert.Null(window.Resolve(Now, SuperDropSignal.Advertisement(friend, epoch + 2)));
        Assert.Null(window.Resolve(Now, SuperDropSignal.Advertisement(stranger, epoch)));
        Assert.Null(window.Resolve(Now, SuperDropSignal.Advertisement(Key(), epoch)));
        Assert.Equal(SuperDropRadioBytes.Hex(SuperDropSignal.Advertisement(own, epoch)), SuperDropRadioBytes.Hex(window.Advertisement(Now)!));
        Assert.Equal(3, window.OwnTokens(Now).Count);
        Assert.Contains(SuperDropSignal.AdvertisedTokenHex(own, epoch + 1), window.OwnTokens(Now));
        // the file carries no key: not the own key, not a held one
        var text = Encoding.UTF8.GetString(window.Encode());
        Assert.DoesNotContain(SuperDropRadioBytes.Hex(own), text);
        Assert.DoesNotContain(SuperDropRadioBytes.Hex(friend), text);
        Assert.DoesNotContain(b, text);
    }

    [Fact]
    public void TheWindowEndsAfterThreeDaysAndNeverInventsATokenAfter()
    {
        var own = Key();
        var window = SuperDropSignalWindow.Make(own, new Dictionary<string, byte[]>(), new HashSet<string>(), Now);
        Assert.Null(window.StateAt(Now));
        Assert.Null(window.StateAt(Now + 2 * 86400));
        Assert.Equal(SuperDropSignalWindow.Unusable.UsedUp, window.StateAt(Now + 4 * 86400));
        Assert.Null(window.Advertisement(Now + 4 * 86400));
        Assert.Empty(window.OwnTokens(Now + 4 * 86400).Where(t => window.Advertisement(Now + 4 * 86400) is not null));
        Assert.Equal(SuperDropSignalWindow.Unusable.NotYet, window.StateAt(Now - 3 * 900));
        Assert.Null(window.Resolve(Now + 4 * 86400, SuperDropSignal.Advertisement(own, SuperDropSignal.Epoch(Now + 4 * 86400))));
    }

    [Fact]
    public void TheWindowFileIsReadStrictly()
    {
        var friend = Key();
        var a = NewId();
        var window = SuperDropSignalWindow.Make(Key(), new Dictionary<string, byte[]> { [a] = friend }, new HashSet<string> { a }, Now);
        var back = Assert.IsType<SuperDropSignalWindow.ReadResult.Window>(SuperDropSignalWindow.Parse(window.Encode())).Value;
        Assert.Equal(window.From, back.From);
        Assert.Equal(a, back.Resolve(Now, SuperDropSignal.Advertisement(friend, SuperDropSignal.Epoch(Now))));
        SuperDropSignalWindow.Unusable Bad(byte[]? data) => Assert.IsType<SuperDropSignalWindow.ReadResult.Bad>(SuperDropSignalWindow.Parse(data)).Why;
        Assert.Equal(SuperDropSignalWindow.Unusable.Missing, Bad(null));
        Assert.Equal(SuperDropSignalWindow.Unusable.Damaged, Bad("{"u8.ToArray()));
        Assert.Equal(SuperDropSignalWindow.Unusable.Damaged, Bad(new byte[SuperDropSignalWindow.MaxBytes + 1]));
        var text = Encoding.UTF8.GetString(window.Encode());
        Assert.Equal(SuperDropSignalWindow.Unusable.WrongVersion, Bad(Encoding.UTF8.GetBytes(text.Replace("\"version\":1", "\"version\":2"))));
        // an own row of the wrong length is no window; a computer row of the wrong length is dropped
        var doc = JsonDocument.Parse(text).RootElement;
        var ownHex = doc.GetProperty("own").GetString()!;
        Assert.Equal(SuperDropSignalWindow.Unusable.NoOwnRow, Bad(Encoding.UTF8.GetBytes(text.Replace(ownHex, ownHex[2..]))));
        var rowHex = doc.GetProperty("computers").GetProperty(a).GetString()!;
        var shortRow = Assert.IsType<SuperDropSignalWindow.ReadResult.Window>(SuperDropSignalWindow.Parse(Encoding.UTF8.GetBytes(text.Replace(rowHex, rowHex[2..])))).Value;
        Assert.Empty(shortRow.Computers);
        // more than 63 computers: the rest are left out
        var held = Enumerable.Range(0, 70).Select(_ => NewId()).ToDictionary(x => x, _ => Key());
        Assert.Equal(63, SuperDropSignalWindow.Make(Key(), held, held.Keys.ToHashSet(), Now).Computers.Count);
    }

    [Fact]
    public void ACacheDrawsAsTheRuleSays()
    {
        var id = NewId();
        SuperDropHelperCacheEntry Entry(double seen, bool trusted) => new(id, "ANNA", "mac", null, null, SuperDropCacheSource.Bluetooth, seen, null, 2.0, 7, trusted);
        Assert.Equal(SuperDropCachedDrawing.Live, SuperDropHelperCache.Drawing(Entry(Now - 59, true), Now));
        Assert.Equal(SuperDropCachedDrawing.Live, SuperDropHelperCache.Drawing(Entry(Now - 60, false), Now));
        Assert.Equal(SuperDropCachedDrawing.Grey, SuperDropHelperCache.Drawing(Entry(Now - 61, true), Now));
        Assert.Equal(SuperDropCachedDrawing.Gone, SuperDropHelperCache.Drawing(Entry(Now - 61, false), Now));
    }

    [Fact]
    public void ACacheIsCutToItsLimitsAndLenient()
    {
        var entries = Enumerable.Range(0, 100).Select(i => new SuperDropHelperCacheEntry(NewId(), new string('é', 200) + "\u202e", "MAC os!", "m\u0001odel", "Blue1", SuperDropCacheSource.Network, Now - i, "bogus", 500.0, 5, true)).ToList();
        entries.Add(entries[0] with { Id = "not an id" });
        entries.Add(entries[1] with { Seen = Now + 10 * 86400 });
        entries.Add(entries[2] with { Seen = double.NaN });
        var cache = new SuperDropHelperCache { Entries = entries, NoBluetooth = "Damaged9!" }.Normalized(Now);
        Assert.Equal(64, cache.Entries.Count);
        Assert.True(cache.Entries.All(e => Encoding.UTF8.GetByteCount(e.Name) <= 80 && !e.Name.Contains('\u202e')));
        Assert.True(cache.Entries.All(e => e.Road is null && e.Metres is null && e.Samples == 0 && e.Colour == "blue" && e.Os == "macos"));
        Assert.Equal("Damaged", cache.NoBluetooth);
        Assert.True(cache.Encode().Length <= SuperDropHelperCache.MaxBytes);
        // the newest of an ID wins
        var one = NewId();
        var twice = new SuperDropHelperCache { Entries = [entries[0] with { Id = one, Seen = Now - 5, Name = "old" }, entries[0] with { Id = one, Seen = Now - 1, Name = "new" }] }.Normalized(Now);
        Assert.Equal("new", Assert.Single(twice.Entries).Name);
        // a file round trips; damage is nothing; one bad entry costs only itself
        var back = SuperDropHelperCache.Parse(cache.Encode(), Now);
        Assert.Equal(cache.Entries.Count, back.Entries.Count);
        Assert.Empty(SuperDropHelperCache.Parse("nope"u8.ToArray(), Now).Entries);
        Assert.Empty(SuperDropHelperCache.Parse(null, Now).Entries);
        Assert.Empty(SuperDropHelperCache.Parse(new byte[SuperDropHelperCache.MaxBytes + 2000], Now).Entries);
        Assert.Empty(SuperDropHelperCache.Parse("{\"version\":9,\"entries\":[]}"u8.ToArray(), Now).Entries);
        var good = Encoding.UTF8.GetString(new SuperDropHelperCache { Entries = [entries[0]] }.Normalized(Now).Encode());
        var mixed = good.Replace("\"entries\":[", "\"entries\":[{\"id\":5},");
        Assert.Single(SuperDropHelperCache.Parse(Encoding.UTF8.GetBytes(mixed), Now).Entries);
    }

    [Fact]
    public void TheCachePlanDrawsOnlyWhatIsTrustedAndNotBlockedAndNeverMe()
    {
        var me = NewId();
        var near = NewId();
        var old = NewId();
        var stranger = NewId();
        var blocked = NewId();
        SuperDropHelperCacheEntry E(string id, double age, bool trusted) => new(id, "X", "mac", null, null, SuperDropCacheSource.Bluetooth, Now - age, null, null, 0, trusted);
        var cache = new SuperDropHelperCache { Entries = [E(me, 1, true), E(near, 10, true), E(old, 600, true), E(stranger, 600, false), E(blocked, 10, true)] };
        var trusted = new HashSet<string> { me, near, old, blocked };
        var plan = SuperDropCachePlan.Make(cache, me, trusted.Contains, id => id == blocked, Now, false);
        Assert.Equal([near], plan.Live.Select(e => e.Id));
        Assert.Equal([old], plan.Grey.Select(e => e.Id));
        // once the app's own discovery has answered, nothing is drawn as live from the cache
        var confirmed = SuperDropCachePlan.Make(cache, me, trusted.Contains, id => id == blocked, Now, true);
        Assert.Empty(confirmed.Live);
        Assert.Equal(2, confirmed.Grey.Count);
    }

    // the stand-in air

    [Fact]
    public void TheAirUsesTheMacsFileFormat()
    {
        var dir = Path.Combine(Path.GetTempPath(), "se-air-" + Guid.NewGuid().ToString("N"));
        try
        {
            var now = DateTimeOffset.FromUnixTimeSeconds((long)Now);
            var adv = SuperDropSignal.Advertisement(Key(), 5);
            SuperDropStandInAir.Write(adv, [1.5, 2.5], dir, 4242, now);
            using var doc = JsonDocument.Parse(File.ReadAllText(SuperDropStandInAir.AdvertisementPath(dir, 4242)));
            Assert.Equal(["adv", "at", "pid", "t"], doc.RootElement.EnumerateObject().Select(p => p.Name).OrderBy(x => x));
            Assert.Equal(4242, doc.RootElement.GetProperty("pid").GetInt32());
            Assert.Equal(SuperDropRadioBytes.Hex(adv), doc.RootElement.GetProperty("adv").GetString());
            var speaker = Assert.Single(SuperDropStandInAir.Live(dir, now));
            Assert.Equal(adv, speaker.Bytes);
            // a heartbeat older than four seconds is a speaker that stopped
            Assert.Empty(SuperDropStandInAir.Live(dir, now.AddSeconds(4.5)));
            // a file the Mac wrote the same way is read (hand-made text)
            File.WriteAllText(SuperDropStandInAir.AdvertisementPath(dir, 77), $"{{\"adv\":\"{SuperDropRadioBytes.Hex(adv)}\",\"at\":[0.0,0.0],\"t\":{Now},\"pid\":77}}");
            Assert.Equal(2, SuperDropStandInAir.Live(dir, now).Count);
            File.WriteAllText(SuperDropStandInAir.AdvertisementPath(dir, 78), "garbage");
            Assert.Equal(2, SuperDropStandInAir.Live(dir, now).Count);
            SuperDropStandInAir.Remove(dir, 4242);
            Assert.Single(SuperDropStandInAir.Live(dir, now));
        }
        finally { if (Directory.Exists(dir)) Directory.Delete(dir, true); }
    }

    [Fact]
    public void NearerIsStrongerRangeCutsAndNoiseIsSeededAndSmall()
    {
        var dir = Path.Combine(Path.GetTempPath(), "se-air-" + Guid.NewGuid().ToString("N"));
        try
        {
            var now = DateTimeOffset.FromUnixTimeSeconds((long)Now);
            SuperDropStandInAir.Write(SuperDropSignal.Advertisement(Key(), 5), [1, 0], dir, 1, now);
            SuperDropStandInAir.Write(SuperDropSignal.Advertisement(Key(), 6), [10, 0], dir, 2, now);
            var heard = SuperDropStandInAir.HeardBy(dir, 99, [0, 0], 0, now);
            Assert.Equal(2, heard.Count);
            Assert.True(heard[0].Rssi > heard[1].Rssi);
            // a listener never hears itself
            Assert.Single(SuperDropStandInAir.HeardBy(dir, 1, [0, 0], 0, now));
            // range
            Assert.Single(SuperDropStandInAir.HeardBy(dir, 99, [0, 0], 0, now, 5));
            Assert.Empty(SuperDropStandInAir.HeardBy(dir, 99, [0, 0], 0, now, 0.5));
            Assert.True(SuperDropStandInAir.InRange([0, 0], [3, 4], 5));
            Assert.False(SuperDropStandInAir.InRange([0, 0], [3, 4], 4.9));
            Assert.False(SuperDropStandInAir.InRange(null, [3, 4], 5));
            Assert.True(SuperDropStandInAir.InRange(null, null, null));
            // same step, same number; and a still room does not drift: the mean of many steps is near zero and the spread near one
            Assert.Equal(SuperDropStandInAir.Noise(1, 2, 7), SuperDropStandInAir.Noise(1, 2, 7));
            var values = Enumerable.Range(0, 4000).Select(i => SuperDropStandInAir.Noise(3, 4, (ulong)i)).ToList();
            Assert.InRange(values.Average(), -0.06, 0.06);
            Assert.InRange(Math.Sqrt(values.Average(v => v * v)), 0.9, 1.1);
            var steps = Enumerable.Range(0, 2000).Select(i => SuperDropStandInAir.Noise(3, 4, (ulong)i)).ToList();
            var lag = Enumerable.Range(1, steps.Count - 1).Average(i => steps[i] * steps[i - 1]);
            Assert.InRange(lag, -0.08, 0.08);   // no slow drift from one step to the next
        }
        finally { if (Directory.Exists(dir)) Directory.Delete(dir, true); }
    }

    [Fact]
    public void TheSeamIsHonouredOnlyUnderE2E()
    {
        var vars = new Dictionary<string, string>
        {
            ["SE_SUPERDROP_BLUETOOTH_DIR"] = @"C:\air", ["SE_SUPERDROP_BLUETOOTH_AT"] = "1.5,2", ["SE_SUPERDROP_BLUETOOTH_STATE"] = "poweredOff",
            ["SE_SUPERDROP_BLUETOOTH_RANGE"] = "6", ["SE_SUPERDROP_WIFI_DIR"] = @"C:\wifi", ["SE_SUPERDROP_BT_DUTY_MS"] = "200:1000", ["SE_SUPERDROP_SHARE_HANDSHAKE_MS"] = "250",
        };
        var off = SuperDropRadioEnvironment.Read(k => vars.GetValueOrDefault(k));
        Assert.Null(off.BluetoothDirectory);
        Assert.Null(off.WifiDirectory);
        Assert.Null(off.BluetoothAt);
        Assert.Equal("poweredOn", off.BluetoothState);
        Assert.Null(off.BluetoothRange);
        Assert.Equal(30.0, off.Duty.Period);
        Assert.Equal(TimeSpan.FromSeconds(10), off.ShareHandshake);
        vars["SE_E2E"] = "1";
        var on = SuperDropRadioEnvironment.Read(k => vars.GetValueOrDefault(k));
        Assert.Equal(@"C:\air", on.BluetoothDirectory);
        Assert.Equal([1.5, 2], on.BluetoothAt);
        Assert.Equal("poweredOff", on.BluetoothState);
        Assert.Equal(6, on.BluetoothRange);
        Assert.Equal(@"C:\wifi", on.WifiDirectory);
        Assert.Equal(0.2, on.Duty.Burst);
        Assert.Equal(TimeSpan.FromMilliseconds(250), on.ShareHandshake);
    }
}
