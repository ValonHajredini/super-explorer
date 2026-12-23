using System.Net;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

public class SuperDropDirectoryTransportTests
{
    private static SuperDropId Id(byte seed) => SuperDropId.FromBytes(Enumerable.Range(0, 20).Select(i => (byte)(seed + i)).ToArray());
    private static readonly TimeSpan Fast = TimeSpan.FromMilliseconds(80);

    private sealed class Collector
    {
        public readonly List<SuperDropFoundService> Found = [];
        public readonly List<string> Gone = [];
        public Collector(ISuperDropTransport transport) { transport.Found += s => { lock (Found) Found.Add(s); }; transport.Gone += n => { lock (Gone) Gone.Add(n); }; }
        public async Task<SuperDropFoundService> WaitFound(string name)
        {
            var until = DateTime.UtcNow.AddSeconds(10);
            while (DateTime.UtcNow < until) { lock (Found) { var f = Found.LastOrDefault(s => s.ServiceName == name); if (f is not null) return f; } await Task.Delay(20); }
            throw new TimeoutException("not found: " + name);
        }
        public async Task WaitGone(string name)
        {
            var until = DateTime.UtcNow.AddSeconds(10);
            while (DateTime.UtcNow < until) { lock (Gone) { if (Gone.Contains(name)) return; } await Task.Delay(20); }
            throw new TimeoutException("not gone: " + name);
        }
    }

    [Fact]
    public async Task TwoComputersFindEachOtherWithTheTxtBytesExactAndSeeTheGoodbye()
    {
        using var folder = new TempFolder();
        await using var a = new SuperDropDirectoryTransport(folder.Path, Fast);
        await using var b = new SuperDropDirectoryTransport(folder.Path, Fast);
        var seenByB = new Collector(b);
        a.StartBrowsing();
        b.StartBrowsing();
        var all = Enumerable.Range(0, 256).Select(i => (byte)i).ToArray(); // every byte value: the transport never looks at it
        await a.AnnounceAsync(Id(1), all, 45871);
        var found = await seenByB.WaitFound(Id(1).InstanceName);
        Assert.Equal(all, found.Txt);
        var endpoint = Assert.Single(found.Endpoints);
        Assert.Equal(IPAddress.Loopback, endpoint.Address);
        Assert.Equal(45871, endpoint.Port);
        // replaced announcement is told again
        await a.AnnounceAsync(Id(1), [1, 2, 3], 50000);
        var again = await WaitFor(seenByB, s => s.Txt.SequenceEqual(new byte[] { 1, 2, 3 }));
        Assert.Equal(50000, again.Endpoints[0].Port);
        await a.WithdrawAsync();
        await seenByB.WaitGone(Id(1).InstanceName);
        Assert.False(a.Status.Announcing);
    }

    private static async Task<SuperDropFoundService> WaitFor(Collector c, Func<SuperDropFoundService, bool> test)
    {
        var until = DateTime.UtcNow.AddSeconds(10);
        while (DateTime.UtcNow < until) { lock (c.Found) { var f = c.Found.LastOrDefault(test); if (f is not null) return f; } await Task.Delay(20); }
        throw new TimeoutException();
    }

    [Fact]
    public async Task AFileInTheMacsOwnFormatIsReadAndADeadProcessAndDamageAreIgnored()
    {
        using var folder = new TempFolder();
        await using var b = new SuperDropDirectoryTransport(folder.Path, Fast);
        var seen = new Collector(b);
        b.StartBrowsing();
        var txt = Convert.FromHexString("03763d312669643d4e474636555936342d49535255495a52372d3646424a563251512d515157374536334c");
        var mine = Environment.ProcessId;
        // what Swift's JSONEncoder writes: Data as base64, ints as numbers
        folder.File("NGF6UY64ISRUIZR76FBJV2QQQQW7E63L.json", "{\"txt\":\"" + Convert.ToBase64String(txt) + "\",\"port\":52001,\"pid\":" + mine + ",\"roads\":[{\"kind\":\"cable\",\"port\":52002},{\"kind\":\"wifi\",\"port\":52003}]}");
        var found = await seen.WaitFound("SD-NGF6UY64ISRUIZR76FBJV2QQQQW7E63L");
        Assert.Equal(txt, found.Txt);
        Assert.Equal([(SuperDropRoadKind.Cable, 52002), (SuperDropRoadKind.Wifi, 52003)], found.Endpoints.Select(e => (e.Road, e.Port)).ToArray());
        // a record with no port: no endpoint
        folder.File("NOPORTNOPORTNOPORTNOPORTNOPORT22.json", "{\"txt\":\"AA==\",\"port\":0,\"pid\":" + mine + "}");
        Assert.Empty((await seen.WaitFound("SD-NOPORTNOPORTNOPORTNOPORTNOPORT22")).Endpoints);
        // a killed app's file, a damaged file, a file of another shape
        var dead = StartAndEndAProcess();
        folder.File("DEADDEADDEADDEADDEADDEADDEADDEAD.json", "{\"txt\":\"AA==\",\"port\":1000,\"pid\":" + dead + "}");
        folder.File("BROKENBROKENBROKENBROKENBROKENBR.json", "{ nope");
        folder.File("SHAPESHAPESHAPESHAPESHAPESHAPESHA.json", "[1,2]");
        await Task.Delay(500);
        lock (seen.Found) Assert.DoesNotContain(seen.Found, s => s.ServiceName.Contains("DEAD") || s.ServiceName.Contains("BROKEN") || s.ServiceName.Contains("SHAPE"));
        // the file goes: gone
        File.Delete(Path.Combine(folder.Path, "NGF6UY64ISRUIZR76FBJV2QQQQW7E63L.json"));
        await seen.WaitGone("SD-NGF6UY64ISRUIZR76FBJV2QQQQW7E63L");
    }

    private static int StartAndEndAProcess()
    {
        using var process = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("cmd.exe", "/c exit 0") { CreateNoWindow = true, UseShellExecute = false })!;
        var id = process.Id;
        process.WaitForExit();
        return id;
    }

    [Fact]
    public async Task DeclaredRoadsAreAnnouncedAndTheWriteIsAtomic()
    {
        using var folder = new TempFolder();
        await using var a = new SuperDropDirectoryTransport(folder.Path, Fast);
        await using var b = new SuperDropDirectoryTransport(folder.Path, Fast);
        var seen = new Collector(b);
        b.StartBrowsing();
        a.SetRoads([(SuperDropRoadKind.Wifi, 4001), (SuperDropRoadKind.Cable, 4002)]);
        await a.AnnounceAsync(Id(7), [9], 4000);
        var found = await seen.WaitFound(Id(7).InstanceName);
        Assert.Equal([(SuperDropRoadKind.Wifi, 4001), (SuperDropRoadKind.Cable, 4002)], found.Endpoints.Select(e => (e.Road, e.Port)).ToArray());
        // hammering the announcement never shows a reader half a file: every service ever found parses, and no temporary file is left
        var stop = false;
        var writer = Task.Run(async () => { for (var i = 0; i < 300 && !stop; i++) await a.AnnounceAsync(Id(7), new byte[200].Select(_ => (byte)i).ToArray(), 4000 + i); });
        await writer;
        await Task.Delay(300);
        lock (seen.Found) Assert.All(seen.Found, s => Assert.True(s.Txt.Length is 1 or 200));
        Assert.Empty(Directory.GetFiles(folder.Path, "*.tmp"));
    }

    [Fact]
    public async Task TheSilentTransportDoesNothing()
    {
        await using var silent = new SuperDropSilentTransport();
        var any = false;
        silent.Found += _ => any = true;
        silent.StartBrowsing();
        await silent.AnnounceAsync(Id(1), [1], 1);
        Assert.False(any);
        Assert.False(silent.Status.Announcing);
    }

    [Fact]
    public void TheJsonFilesLiveOnlyUnderSettingsAndSuperdropAndReplaceAtomically()
    {
        using var folder = new TempFolder();
        var files = new SuperDropJsonFiles(folder.Path);
        Assert.Null(files.Read("superdrop-trust"));
        files.Write("superdrop-trust", "{\"a\":1}");
        files.Write("superdrop-trust", "{\"a\":2}");
        Assert.Equal("{\"a\":2}", files.Read("superdrop-trust"));
        Assert.True(File.Exists(Path.Combine(folder.Path, "settings", "superdrop-trust.json")));
        files.Write("superdrop/helper-cache", "{}");
        Assert.True(File.Exists(Path.Combine(folder.Path, "superdrop", "helper-cache.json")));
        Assert.Empty(Directory.GetFiles(folder.Path, "*.tmp", SearchOption.AllDirectories));
        foreach (var bad in new[] { "..\\x", "../x", "a/b", "superdrop/../x", "C:\\x", "", "UPPER", "x\0y", "superdrop/", "con:", "a b", "..", "superdrop/.." })
        {
            Assert.Null(files.Path(bad));
            Assert.Null(files.Read(bad));
            Assert.Throws<ArgumentException>(() => files.Write(bad, "x"));
        }
        Assert.Empty(Directory.GetFileSystemEntries(folder.Path).Where(e => Path.GetFileName(e) is not ("settings" or "superdrop")));
    }
}
