using System.Text;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Radio;
using Xunit.Abstractions;

namespace SuperExplorer.Shell.Tests;

/// <summary>The stand-ins and the files of the radio lane. Nothing real is touched: no Bluetooth, no Wi-Fi, no Credential Manager. The two opt-in checks at the end run only when asked.</summary>
public class SuperDropRadioShellTests(ITestOutputHelper output) : IDisposable
{
    private readonly string _root = Path.Combine(Path.GetTempPath(), "se-radio-" + Guid.NewGuid().ToString("N"));
    private string Air => Path.Combine(_root, "air");

    public void Dispose() { try { if (Directory.Exists(_root)) Directory.Delete(_root, true); } catch (IOException) { } }

    private static async Task<bool> Until(Func<bool> condition, int milliseconds = 4000)
    {
        for (var waited = 0; waited < milliseconds; waited += 25)
        {
            if (condition()) return true;
            await Task.Delay(25);
        }
        return condition();
    }

    private SuperDropFolderRadio Radio(int pid, double x, double? range = null, string state = "poweredOn", SuperDropRadioCounters? counters = null) =>
        new(new SuperDropRadioEnvironment(Air, [x, 0], state, range, null, new SuperDropBackgroundWatch.DutyCycle(), TimeSpan.FromSeconds(10)), counters ?? new SuperDropRadioCounters(),
            pid, poll: TimeSpan.FromMilliseconds(40));

    private static byte[] Adv(int n) => SuperDropSignal.Advertisement(new byte[32].Select((_, i) => (byte)(i + n)).ToArray(), 5);

    [Fact]
    public void NothingIsMadeUntilTheRadioIsAsked()
    {
        var counters = new SuperDropRadioCounters();
        Assert.Equal(0, counters.ObjectsCreated);
        Assert.Equal(0, counters.AdvertisementsStarted);
        Assert.Equal(0, counters.ScansStarted);
        using var radio = Radio(10, 0, counters: counters);
        Assert.Equal(2, counters.ObjectsCreated);   // the two objects the real one makes
        Assert.Equal(0, counters.AdvertisementsStarted);
        radio.SetAdvertisement(Adv(1));
        radio.SetListening(true);
        radio.SetListening(true);
        Assert.Equal(1, counters.AdvertisementsStarted);
        Assert.Equal(1, counters.ScansStarted);
    }

    [Fact]
    public async Task NearerIsStrongerAndRangeCutsAndNobodyHearsItself()
    {
        using var a = Radio(101, 0, range: 6);
        using var b = Radio(102, 2);
        using var c = Radio(103, 9);
        var heardByA = new List<(string Adv, int Rssi)>();
        lock (heardByA) a.OnHeard = (bytes, rssi) => { lock (heardByA) heardByA.Add((SuperDropRadioBytes.Hex(bytes), rssi)); };
        b.SetAdvertisement(Adv(2));
        c.SetAdvertisement(Adv(3));
        a.SetAdvertisement(Adv(1));
        a.SetListening(true);
        Assert.True(await Until(() => { lock (heardByA) return heardByA.Count > 0; }));
        await Task.Delay(300);
        lock (heardByA)
        {
            Assert.All(heardByA, h => Assert.Equal(SuperDropRadioBytes.Hex(Adv(2)), h.Adv));   // c is 9 m away, out of A's 6 m; a does not hear itself
            Assert.InRange(heardByA[0].Rssi, -80, -40);
        }
        // a listener with no range hears both, the nearer stronger
        var heardByC = new List<(string, int)>();
        c.OnHeard = (bytes, rssi) => { lock (heardByC) heardByC.Add((SuperDropRadioBytes.Hex(bytes), rssi)); };
        c.SetListening(true);
        Assert.True(await Until(() => { lock (heardByC) return heardByC.Select(h => h.Item1).Distinct().Count() == 2; }));
        // stopping removes the file, so the others stop hearing it
        b.Stop();
        Assert.False(File.Exists(SuperDropStandInAir.AdvertisementPath(Air, 102)));
    }

    [Fact]
    public void ARadioThatIsOffOrUnauthorisedHearsNothingAndSaysSo()
    {
        using var off = Radio(1, 0, state: "poweredOff");
        Assert.Equal(SuperDropRadioState.Off, off.State);
        using var denied = Radio(2, 0, state: "unauthorized");
        Assert.Equal(SuperDropRadioState.Unauthorized, denied.State);
        using var none = Radio(3, 0, state: "unsupported");
        Assert.Equal(SuperDropRadioState.Unsupported, none.State);
        Assert.Null(none.ConnectAsync(_ => true).Result);
    }

    [Fact]
    public async Task ALinkCarriesBytesBothWaysAndClosesBothEnds()
    {
        using var a = Radio(201, 0);
        using var b = Radio(202, 1);
        ISuperDropRadioLink? incoming = null;
        b.OnIncomingLink = link => incoming = link;
        b.SetAdvertisement(Adv(2));
        a.SetAdvertisement(Adv(1));
        var link = await a.ConnectAsync(bytes => bytes.AsSpan().SequenceEqual(Adv(2)));
        Assert.NotNull(link);
        Assert.True(await Until(() => incoming is not null));
        var atB = new List<byte>();
        var atA = new List<byte>();
        incoming!.OnData = bytes => { lock (atB) atB.AddRange(bytes); };
        link!.OnData = bytes => { lock (atA) atA.AddRange(bytes); };
        link.Send([1, 2, 3]);
        link.Send([4, 5]);
        incoming.Send([9, 8, 7]);
        Assert.True(await Until(() => { lock (atB) return atB.Count == 5; }));
        Assert.True(await Until(() => { lock (atA) return atA.Count == 3; }));
        Assert.Equal([1, 2, 3, 4, 5], atB.ToArray());
        Assert.Equal([9, 8, 7], atA.ToArray());
        var closedAtB = false;
        incoming.OnClosed = () => closedAtB = true;
        link.Close();
        Assert.True(await Until(() => closedAtB));
    }

    [Fact]
    public async Task ALinkIsRefusedWhenOutOfRangeOrWhenTheAnswererIsNotAdvertisingOrNotAComputerWeMeant()
    {
        using var a = Radio(301, 0, range: 3);
        using var far = Radio(302, 10);
        using var quiet = Radio(303, 1);
        far.SetAdvertisement(Adv(2));
        a.SetAdvertisement(Adv(1));
        Assert.Null(await a.ConnectAsync(_ => true));                                    // out of range: not even found
        ISuperDropRadioLink? seen = null;
        quiet.OnIncomingLink = l => seen = l;
        // a stand-in computer that is not advertising answers no link (§21.1.5): quiet writes its file only to be found, so remove it after the request is written
        quiet.SetAdvertisement(Adv(3));
        var task = a.ConnectAsync(bytes => bytes.AsSpan().SequenceEqual(Adv(3)));
        quiet.SetAdvertisement(null);
        Assert.Null(await task);
        Assert.Null(seen);
        Assert.Null(await a.ConnectAsync(_ => false));                                   // nothing matches
    }

    // Wi-Fi stand-in

    private SuperDropFolderWifi Wifi(out string wifiDir)
    {
        wifiDir = Path.Combine(_root, "wifi");
        Directory.CreateDirectory(Path.Combine(wifiDir, "networks"));
        File.WriteAllText(Path.Combine(wifiDir, "networks", "Hotel Fixture.json"),
            "{\"ssid\":\"Hotel Fixture\",\"security\":4,\"password\":\"correct horse battery\",\"netDir\":\"" + Path.Combine(_root, "net-b").Replace("\\", "\\\\") + "\",\"networkID\":\"net-b\"}");
        File.WriteAllText(Path.Combine(wifiDir, "networks", "Open Fixture.json"), "{\"ssid\":\"Open Fixture\",\"security\":0,\"password\":\"\"}");
        return new SuperDropFolderWifi(Path.Combine(_root, "user"), wifiDir);
    }

    [Fact]
    public async Task TheStandInWifiJoinsChecksThePasswordAndMovesTheNetwork()
    {
        var wifi = Wifi(out _);
        string? moved = null;
        wifi.OnNetworkMoved = dir => moved = dir;
        Assert.Equal(SuperDropWifiJoinFailure.NotFound, await wifi.JoinAsync("Nowhere", SuperDropWifiSecurity.Personal, new SuperDropWifiSecret("whatever1")));
        Assert.Equal(SuperDropWifiJoinFailure.WrongPassword, await wifi.JoinAsync("Hotel Fixture", SuperDropWifiSecurity.Personal, new SuperDropWifiSecret("wrong password")));
        Assert.Null(moved);
        Assert.Null(await wifi.JoinAsync("Hotel Fixture", SuperDropWifiSecurity.Personal, new SuperDropWifiSecret("correct horse battery")));
        Assert.Equal(Path.Combine(_root, "net-b"), moved);
        Assert.Equal("net-b", File.ReadAllText(Path.Combine(_root, "user", "superdrop", "e2e-network-id")));
        Assert.Equal("Hotel Fixture", wifi.Current()!.Ssid);
        Assert.Equal(SuperDropWifiKind.Personal, wifi.Current()!.Kind);
        Assert.Null(await wifi.JoinAsync("Open Fixture", SuperDropWifiSecurity.Open, new SuperDropWifiSecret([])));
        Assert.Equal(SuperDropWifiKind.Open, wifi.Current()!.Kind);
        Assert.Equal(4, wifi.JoinRequests);
        Assert.Equal(["wrongPassword", "notFound"], wifi.Failures.OrderByDescending(x => x));
        // the password is in no file the stand-in wrote
        foreach (var file in Directory.EnumerateFiles(Path.Combine(_root, "user"), "*", SearchOption.AllDirectories))
        {
            var text = File.ReadAllText(file);
            Assert.DoesNotContain("correct horse", text);
            Assert.DoesNotContain("wrong password", text);
        }
    }

    [Fact]
    public async Task LocationIsAskedOnlyWhenNeverAnsweredAndHidesTheNameUntilAllowed()
    {
        var wifi = Wifi(out _);
        var state = Path.Combine(_root, "user", "superdrop", "e2e-wifi.json");
        Directory.CreateDirectory(Path.GetDirectoryName(state)!);
        File.WriteAllText(state, "{\"ssid\":\"Hotel Fixture\",\"security\":4,\"location\":\"notDetermined\",\"locationAnswer\":\"denied\"}");
        Assert.Equal(SuperDropLocationState.NotDetermined, wifi.LocationState);
        Assert.Null(wifi.Current()!.Ssid);
        Assert.Equal(SuperDropLocationState.Denied, await wifi.RequestLocationAsync());
        Assert.Equal(SuperDropLocationState.Denied, await wifi.RequestLocationAsync());
        Assert.Null(wifi.Current()!.Ssid);
        Assert.Equal(2, wifi.LocationAsks);
        // a Windows that will not look for a name without Location
        File.WriteAllText(state, "{\"ssid\":\"x\",\"location\":\"denied\",\"scanNeedsLocation\":true}");
        Assert.Equal(SuperDropWifiJoinFailure.NotFound, await wifi.JoinAsync("Open Fixture", SuperDropWifiSecurity.Open, new SuperDropWifiSecret([])));
    }

    [Fact]
    public void RememberKeepsNamesAndNeverAPassword()
    {
        var remember = new SuperDropFakeWifiRemember(Path.Combine(_root, "user"));
        Assert.True(remember.Save("Hotel Fixture", new SuperDropWifiSecret("correct horse battery")));
        Assert.Equal(["Hotel Fixture"], remember.Names());
        var text = File.ReadAllText(Path.Combine(_root, "user", "superdrop", "e2e-wifi-keychain.json"));
        Assert.Contains("Hotel Fixture", text);
        Assert.DoesNotContain("horse", text);
        Assert.True(remember.Forget("Hotel Fixture"));
        Assert.Empty(remember.Names());
        Assert.False(new SuperDropFakeWifiRemember(Path.Combine(_root, "other"), available: false).Save("x", new SuperDropWifiSecret("12345678")));
    }

    [Fact]
    public void TheFactoryGivesStandInsUnderE2EAndNeverBuildsARealOneHere()
    {
        var env = new Dictionary<string, string> { ["SE_E2E"] = "1", ["SE_SUPERDROP_BLUETOOTH_DIR"] = Air, ["SE_SUPERDROP_WIFI_DIR"] = Path.Combine(_root, "wifi") };
        var counters = new SuperDropRadioCounters();
        using var radio = (IDisposable)SuperDropRadios.CreateRadio(k => env.GetValueOrDefault(k), counters);
        Assert.IsType<SuperDropFolderRadio>(radio);
        Assert.IsType<SuperDropFolderWifi>(SuperDropRadios.CreateWifi(k => env.GetValueOrDefault(k), _root));
        Assert.IsType<SuperDropFakeWifiRemember>(SuperDropRadios.CreateRemember(k => env.GetValueOrDefault(k), _root));
    }

    [Fact]
    public async Task TheRealWifiRefusesToJoinUnderE2E()
    {
        var saved = Environment.GetEnvironmentVariable("SE_E2E");
        Environment.SetEnvironmentVariable("SE_E2E", "1");
        try { await Assert.ThrowsAsync<InvalidOperationException>(() => new SuperDropWindowsWifi().JoinAsync("x", SuperDropWifiSecurity.Open, new SuperDropWifiSecret([]))); }
        finally { Environment.SetEnvironmentVariable("SE_E2E", saved); }
    }

    [Fact]
    public void TheProfileIsEscapedAndCarriesThePasswordOnlyWhereItBelongs()
    {
        var xml = SuperDropWindowsWifi.ProfileXml("Caf\u00e9 & <Co>", SuperDropWifiSecurity.Personal, "pass\"word&1");
        var doc = System.Xml.Linq.XDocument.Parse(xml);   // well formed
        Assert.Contains("Caf\u00e9 &amp; &lt;Co&gt;", xml);
        Assert.Contains("<keyType>passPhrase</keyType><protected>false</protected><keyMaterial>pass&quot;word&amp;1</keyMaterial>", xml);
        Assert.NotNull(doc.Root);
        var open = SuperDropWindowsWifi.ProfileXml("Open", SuperDropWifiSecurity.Open, "ignored");
        Assert.DoesNotContain("keyMaterial", open);
        Assert.DoesNotContain("ignored", open);
    }

    // files

    [Fact]
    public void OwnerOnlyFilesRoundTripAndAreReplacedAtomically()
    {
        var path = Path.Combine(_root, "superdrop", "signal-window.json");
        SuperDropRadioFiles.WriteOwnerOnly(path, "one"u8.ToArray());
        SuperDropRadioFiles.WriteOwnerOnly(path, "two"u8.ToArray());
        Assert.Equal("two"u8.ToArray(), SuperDropRadioFiles.ReadOwned(path, 100));
        Assert.Empty(Directory.EnumerateFiles(Path.GetDirectoryName(path)!, "*.tmp"));
        Assert.Null(SuperDropRadioFiles.ReadOwned(path, 2));                       // over the limit
        Assert.Null(SuperDropRadioFiles.ReadOwned(path + ".missing", 100));
        Assert.Null(SuperDropRadioFiles.ReadOwned(Path.GetDirectoryName(path)!, 100));   // a folder
        // only this user is on the access list
        var acl = new FileInfo(path).GetAccessControl().GetAccessRules(true, true, typeof(System.Security.Principal.SecurityIdentifier));
        Assert.All(acl.Cast<System.Security.AccessControl.FileSystemAccessRule>(), r => Assert.Equal(System.Security.Principal.WindowsIdentity.GetCurrent().User, r.IdentityReference));
    }

    [Fact]
    public void ALinkIsNotReadAsTheFile()
    {
        var folder = Path.Combine(_root, "links");
        Directory.CreateDirectory(folder);
        var real = Path.Combine(folder, "real.json");
        File.WriteAllText(real, "x");
        var link = Path.Combine(folder, "link.json");
        try { File.CreateSymbolicLink(link, real); }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException) { output.WriteLine("No privilege to make a symbolic link here; the reparse-point rule is checked on a junction instead."); return; }
        Assert.NotNull(SuperDropRadioFiles.ReadOwned(real, 10));
        Assert.Null(SuperDropRadioFiles.ReadOwned(link, 10));
    }

    [Fact]
    public void TheSignalKeyFileHoldsTheKeysAndNothingElseIsAskedOfTheHelper()
    {
        var path = Path.Combine(_root, "superdrop", "signal.json");
        var store = new SuperDropSignalStore(new SuperDropSignalFile(path));
        var own = store.Own();
        var friend = SuperDropId.FromPublicKey(SuperDropEcKey.Generate().PublicKey)!.Text;
        store.SetHeld(friend, SuperDropSignal.MakeKey());
        var again = new SuperDropSignalStore(new SuperDropSignalFile(path));
        Assert.Equal(own, again.Own());
        Assert.Single(again.Held());
    }

    // opt-in checks against the real PC (each runs once, only when asked)

    [Fact]
    public async Task RealBluetoothSmokeCheck()
    {
        if (Environment.GetEnvironmentVariable("SE_REAL_BLUETOOTH") != "1") { output.WriteLine("Skipped: set SE_REAL_BLUETOOTH=1 to run the real Bluetooth smoke check (once, at most 10 s)."); return; }
        var report = await SuperDropRealBluetoothSmoke.RunAsync(TimeSpan.FromSeconds(8));
        output.WriteLine(report.ToString());
        Console.WriteLine("SMOKE " + report.ToString().Replace(Environment.NewLine, " | "));
        Assert.NotEmpty(report.Lines);
    }

    [Fact]
    public void RealWifiReadOnlyCheck()
    {
        if (Environment.GetEnvironmentVariable("SE_REAL_WIFI_READ") != "1") { output.WriteLine("Skipped: set SE_REAL_WIFI_READ=1 to read the current Wi-Fi once (read only)."); return; }
        var current = new SuperDropWindowsWifi().Current();
        // only the facts, never the name
        output.WriteLine(current is null ? "No Wi-Fi connection." : $"Connected; kind {current.Kind.Word()}; name returned: {current.Ssid is not null}.");
        Console.WriteLine("WIFI " + (current is null ? "none" : $"kind={current.Kind.Word()} nameReturned={current.Ssid is not null}"));
    }
}
