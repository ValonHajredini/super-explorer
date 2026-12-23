using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

/// <summary>NB13 (rule book §20) against docs/superdrop/samples/signal.json, made by the independent Python script.</summary>
public class SuperDropRadioSignalTests
{
    private const string File = "signal.json";
    private static double Tol(string name) => SuperDropSamples.Load(File).GetProperty("tolerance").GetProperty(name).GetDouble();
    private static double D(JsonElement e) => e.GetDouble();
    private static SuperDropMetrePoint P(JsonElement e) => new(e[0].GetDouble(), e[1].GetDouble());
    private static List<SuperDropMetrePoint> Pts(JsonElement e) => e.EnumerateArray().Select(P).ToList();
    private static bool Near(SuperDropMetrePoint a, SuperDropMetrePoint b, double tol) => Math.Abs(a.X - b.X) <= tol && Math.Abs(a.Y - b.Y) <= tol;

    [Fact]
    public void ConstantsAreTheSamplesConstants()
    {
        var c = SuperDropSamples.Load(File).GetProperty("constants");
        Assert.Equal(c.GetProperty("epochSeconds").GetDouble(), SuperDropSignal.EpochSeconds);
        Assert.Equal(c.GetProperty("magic").GetString(), SuperDropSignal.Hex(SuperDropSignal.Magic));
        Assert.Equal(c.GetProperty("p1m").GetDouble(), SuperDropRanging.P1m);
        Assert.Equal(c.GetProperty("n").GetDouble(), SuperDropRanging.Exponent);
        Assert.Equal(c.GetProperty("medianWindow").GetInt32(), SuperDropRanging.MedianWindow);
        Assert.Equal(c.GetProperty("kalmanP0").GetDouble(), SuperDropRanging.KalmanP0);
        Assert.Equal(c.GetProperty("kalmanQ").GetDouble(), SuperDropRanging.KalmanQ);
        Assert.Equal(c.GetProperty("kalmanR").GetDouble(), SuperDropRanging.KalmanR);
        Assert.Equal(c.GetProperty("smacofIterations").GetInt32(), SuperDropLayout.Iterations);
        Assert.Equal(c.GetProperty("goldenAngle").GetDouble(), SuperDropLayout.GoldenAngle);
        Assert.Equal(c.GetProperty("moveThreshold").GetDouble(), SuperDropLayout.MoveThreshold);
        Assert.Equal(c.GetProperty("moveRelative").GetDouble(), SuperDropLayout.MoveRelative);
        Assert.Equal(c.GetProperty("minPairSamples").GetInt32(), SuperDropRanging.MinPairSamples);
        Assert.Equal(c.GetProperty("ringBase").GetDouble(), SuperDropLayout.RingBase);
        Assert.Equal(c.GetProperty("ringPerMetre").GetDouble(), SuperDropLayout.RingPerMetre);
        Assert.Equal(c.GetProperty("ringMax").GetDouble(), SuperDropLayout.RingMax);
    }

    [Fact]
    public void EpochsAtTheEdges()
    {
        foreach (var row in SuperDropSamples.Section(File, "epochs"))
            Assert.Equal((ulong)row.GetProperty("epoch").GetDouble(), SuperDropSignal.Epoch(D(row.GetProperty("unix"))));
    }

    [Fact]
    public void TokensMatchTheVectors()
    {
        foreach (var row in SuperDropSamples.Section(File, "tokens"))
        {
            var key = SuperDropSamples.Hex(row.GetProperty("key").GetString()!);
            var epoch = (ulong)row.GetProperty("epoch").GetDouble();
            Assert.Equal(row.GetProperty("token").GetString(), SuperDropSignal.Hex(SuperDropSignal.Token(key, epoch)));
            Assert.Equal(row.GetProperty("adv").GetString(), SuperDropSignal.Hex(SuperDropSignal.Advertisement(key, epoch)));
        }
    }

    [Fact]
    public void ResolvingMatchesTheVectors()
    {
        foreach (var row in SuperDropSamples.Section(File, "matching"))
        {
            var held = row.GetProperty("held").EnumerateObject().ToDictionary(p => p.Name, p => SuperDropSamples.Hex(p.Value.GetString()!));
            var got = SuperDropSignal.Resolve(held, D(row.GetProperty("unix")), SuperDropSamples.Hex(row.GetProperty("heard").GetString()!));
            var want = row.GetProperty("resolves");
            Assert.Equal(want.ValueKind == JsonValueKind.Null ? null : want.GetString(), got);
        }
    }

    [Fact]
    public void AStrangerCannotLinkTwoEpochsAndOnlyAKeyHolderResolves()
    {
        var key = SuperDropSignal.MakeKey();
        var a = SuperDropSignal.Advertisement(key, 100);
        var b = SuperDropSignal.Advertisement(key, 101);
        Assert.NotEqual(a, b);
        Assert.NotEqual(a[4..], b[4..]);
        var other = new Dictionary<string, byte[]> { ["OTHER"] = SuperDropSignal.MakeKey() };
        Assert.Null(SuperDropSignal.Resolve(other, 100 * 900, a));
        var mine = new Dictionary<string, byte[]> { ["ME"] = key };
        Assert.Equal("ME", SuperDropSignal.Resolve(mine, 100 * 900 + 899, a));
        Assert.Equal("ME", SuperDropSignal.Resolve(mine, 101 * 900, a));
        Assert.Null(SuperDropSignal.Resolve(mine, 102 * 900, a));
    }

    [Fact]
    public void ToldTokensMustMatchExactly()
    {
        var key = SuperDropSignal.MakeKey();
        var now = SuperDropSignal.Epoch(1_800_000_000);
        var heard = SuperDropSignal.Advertisement(key, now);
        var told = new[] { SuperDropSignal.AdvertisedTokenHex(key, now), SuperDropSignal.AdvertisedTokenHex(key, now + 1) };
        Assert.Equal("X", SuperDropSignal.Resolve(new Dictionary<string, IReadOnlyList<string>> { ["X"] = told }, heard));
        Assert.Null(SuperDropSignal.Resolve(new Dictionary<string, IReadOnlyList<string>> { ["X"] = [told[1]] }, heard));
        Assert.Null(SuperDropSignal.Resolve(new Dictionary<string, IReadOnlyList<string>> { ["X"] = told }, SuperDropSignal.Advertisement(key, now + 2)));
    }

    [Fact]
    public void PathLossMatches()
    {
        foreach (var row in SuperDropSamples.Section(File, "pathloss"))
        {
            var got = SuperDropRanging.PathLoss(row.GetProperty("rssi").GetInt32());
            var want = row.GetProperty("distance");
            if (want.ValueKind == JsonValueKind.Null) Assert.Null(got);
            else Assert.InRange(got!.Value, want.GetDouble() - Tol("distance"), want.GetDouble() + Tol("distance"));
        }
    }

    [Fact]
    public void MedianAndKalmanMatch()
    {
        foreach (var row in SuperDropSamples.Section(File, "filter"))
        {
            var f = new SuperDropRanging.PairFilter();
            var rssi = row.GetProperty("rssi").EnumerateArray().Select(x => x.GetInt32()).ToList();
            var rows = row.GetProperty("rows").EnumerateArray().ToList();
            Assert.Equal(rssi.Count, rows.Count);
            for (var i = 0; i < rssi.Count; i++)
            {
                var step = f.Add(rssi[i]);
                double?[] got = [step.Distance, step.Median, step.Filtered];
                for (var k = 0; k < 3; k++)
                {
                    var want = rows[i][k];
                    if (want.ValueKind == JsonValueKind.Null) Assert.Null(got[k]);
                    else Assert.InRange(got[k]!.Value, want.GetDouble() - Tol("distance"), want.GetDouble() + Tol("distance"));
                }
            }
            Assert.Equal(row.GetProperty("samples").GetInt32(), f.Samples);
        }
    }

    [Fact]
    public void ProcrustesMatches()
    {
        foreach (var row in SuperDropSamples.Section(File, "procrustes"))
        {
            var source = Pts(row.GetProperty("source"));
            var t = SuperDropLayout.Fit(source, Pts(row.GetProperty("target")), row.GetProperty("fitScale").GetBoolean(), row.GetProperty("allowReflection").GetBoolean());
            Assert.Equal(row.GetProperty("reflect").GetBoolean(), t.Reflect);
            Assert.True(Math.Abs(t.Theta - D(row.GetProperty("theta"))) < 1e-6);
            Assert.True(Math.Abs(t.Scale - D(row.GetProperty("scale"))) < 1e-6);
            var want = Pts(row.GetProperty("result"));
            for (var i = 0; i < source.Count; i++) Assert.True(Near(t.Apply(source[i]), want[i], Tol("layout")));
        }
    }

    [Fact]
    public void AMirroredLayoutIsMirroredBackAndNeverStretched()
    {
        SuperDropMetrePoint[] source = [new(1, 0), new(0, 2), new(-1.5, -1)];
        var mirrored = source.Select(p => new SuperDropMetrePoint(p.X, -p.Y)).ToList();
        var t = SuperDropLayout.Fit(source, mirrored, false, true);
        Assert.True(t.Reflect);
        Assert.False(SuperDropLayout.Fit(source, mirrored, false, false).Reflect);
        Assert.Equal(1, t.Scale);
    }

    [Fact]
    public void AnchorsTurnTheLayout()
    {
        foreach (var row in SuperDropSamples.Section(File, "anchors"))
        {
            var layout = row.GetProperty("layout").EnumerateObject().ToDictionary(p => p.Name, p => P(p.Value));
            var placed = row.GetProperty("placed").EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetDouble());
            var ids = placed.Keys.OrderBy(x => x, StringComparer.Ordinal).ToList();
            var t = SuperDropLayout.Fit(ids.Select(i => SuperDropLayout.Unit(layout[i])!.Value).ToList(), ids.Select(i => SuperDropLayout.Direction(placed[i])).ToList(), false, ids.Count >= 2);
            Assert.Equal(row.GetProperty("reflect").GetBoolean(), t.Reflect);
            foreach (var p in row.GetProperty("result").EnumerateObject()) Assert.True(Near(t.Apply(layout[p.Name]), P(p.Value), Tol("layout")), p.Name);
        }
    }

    [Fact]
    public void ThresholdAndPlaces()
    {
        foreach (var row in SuperDropSamples.Section(File, "threshold"))
        {
            Dictionary<string, SuperDropMetrePoint> Read(string k) => row.GetProperty(k).EnumerateObject().ToDictionary(p => p.Name, p => P(p.Value));
            var got = SuperDropLayout.Threshold(Read("shown"), Read("new"));
            var want = Read("result");
            Assert.Equal(want.Keys.OrderBy(x => x), got.Keys.OrderBy(x => x));
            foreach (var (k, p) in want) Assert.True(Near(got[k], p, 1e-9), row.GetProperty("name").GetString());
        }
        foreach (var row in SuperDropSamples.Section(File, "places"))
        {
            var p = SuperDropLayout.Place(new SuperDropMetrePoint(D(row.GetProperty("x")), D(row.GetProperty("y"))));
            Assert.True(Math.Abs(p.Angle - D(row.GetProperty("angle"))) < 1e-9);
            Assert.True(Math.Abs(p.Distance - D(row.GetProperty("distance"))) < 1e-9);
        }
    }

    [Fact]
    public void ConnectedPoints()
    {
        foreach (var row in SuperDropSamples.Section(File, "connected"))
        {
            var pairs = row.GetProperty("pairs").EnumerateArray().Select(p => new SuperDropIndexPair(p[0].GetInt32(), p[1].GetInt32()));
            Assert.Equal(row.GetProperty("reachable").EnumerateArray().Select(x => x.GetInt32()), SuperDropLayout.Connected(row.GetProperty("count").GetInt32(), pairs));
        }
    }

    private static (Dictionary<SuperDropIndexPair, double> Deltas, SuperDropMetrePoint[] Layout) RunRoom(int count, Dictionary<string, List<int>> series)
    {
        var directed = new List<(string, string, double, int)>();
        foreach (var (key, values) in series)
        {
            var f = new SuperDropRanging.PairFilter();
            double? last = null;
            foreach (var v in values) if (f.Add(v).Filtered is { } x) last = x;
            if (last is { } l && f.Samples >= SuperDropRanging.MinPairSamples)
            {
                var parts = key.Split('>');
                directed.Add((parts[0], parts[1], l, f.Samples));
            }
        }
        var deltas = new Dictionary<SuperDropIndexPair, double>();
        foreach (var (pair, d) in SuperDropRanging.Combine(directed)) deltas[new SuperDropIndexPair(int.Parse(pair.A), int.Parse(pair.B))] = d;
        return (deltas, SuperDropLayout.Smacof(count, deltas) ?? []);
    }

    private static Dictionary<string, List<int>> Series(JsonElement e) => e.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.EnumerateArray().Select(x => x.GetInt32()).ToList());

    [Fact]
    public void RoomsGiveTheSamplesDeltasLayoutsAndMeanErrors()
    {
        var rooms = SuperDropSamples.Section(File, "rooms");
        Assert.True(rooms.Count >= 6);
        foreach (var room in rooms)
        {
            var name = room.GetProperty("name").GetString();
            var got = RunRoom(room.GetProperty("count").GetInt32(), Series(room.GetProperty("series")));
            foreach (var row in room.GetProperty("deltas").EnumerateArray())
                Assert.True(Math.Abs(got.Deltas[new SuperDropIndexPair(row[0].GetInt32(), row[1].GetInt32())] - row[2].GetDouble()) <= Tol("distance"), name);
            var want = Pts(room.GetProperty("layout"));
            Assert.Equal(want.Count, got.Layout.Length);
            for (var i = 0; i < want.Count; i++) Assert.True(Near(got.Layout[i], want[i], Tol("layout")), name + " layout");
            var truth = Pts(room.GetProperty("truth"));
            var t = SuperDropLayout.Fit(got.Layout.Skip(1).ToList(), truth.Skip(1).ToList(), false, true);
            var aligned = got.Layout.Select(t.Apply).ToList();
            var wantAligned = Pts(room.GetProperty("alignedToTruth"));
            for (var i = 0; i < aligned.Count; i++) Assert.True(Near(aligned[i], wantAligned[i], Tol("layout")), name + " aligned");
            var error = Enumerable.Range(1, truth.Count - 1).Average(i => aligned[i].DistanceTo(truth[i]));
            Assert.True(Math.Abs(error - D(room.GetProperty("meanError"))) < 1e-3, name);
            if (room.GetProperty("withinTarget").GetBoolean()) Assert.True(error < 1.5, $"{name} {error}");
        }
    }

    [Fact]
    public void AStillRoomDoesNotTremble()
    {
        var sequence = SuperDropSamples.Load(File).GetProperty("sequence");
        var room = SuperDropSamples.Section(File, "rooms").First(r => r.GetProperty("name").GetString() == sequence.GetProperty("room").GetString());
        var count = room.GetProperty("count").GetInt32();
        var full = Series(room.GetProperty("series"));
        var shown = new Dictionary<int, SuperDropMetrePoint>();
        var steps = 0;
        foreach (var step in sequence.GetProperty("steps").EnumerateArray())
        {
            var cut = step.GetProperty("cut").GetInt32();
            var cutSeries = full.ToDictionary(p => p.Key, p => p.Value.Take((int)(p.Value.Count * (double)cut / 120.0)).ToList());
            var got = RunRoom(count, cutSeries);
            var ids = Enumerable.Range(1, count - 1).ToList();
            var t = SuperDropLayout.Transform.Identity;
            if (shown.Count > 0)
            {
                var common = ids.Where(shown.ContainsKey).ToList();
                t = SuperDropLayout.Fit(common.Select(i => got.Layout[i]).ToList(), common.Select(i => shown[i]).ToList(), false, true);
            }
            var aligned = ids.ToDictionary(i => i, i => t.Apply(got.Layout[i]));
            var before = new Dictionary<int, SuperDropMetrePoint>(shown);
            shown = SuperDropLayout.Threshold(shown, aligned);
            foreach (var p in step.GetProperty("shown").EnumerateObject()) Assert.True(Near(shown[int.Parse(p.Name)], P(p.Value), Tol("layout")), $"step {cut} node {p.Name}");
            foreach (var i in ids)
                if (before.TryGetValue(i, out var b) && shown[i] != b)
                    Assert.True(aligned[i].DistanceTo(b) > Math.Max(SuperDropLayout.MoveThreshold, SuperDropLayout.MoveRelative * b.Length));
            steps++;
        }
        Assert.Equal(7, steps);
    }

    [Fact]
    public void ArrangeKeepsWhatIsShownAndTurnsToAnchors()
    {
        var all = new Dictionary<string, SuperDropMetrePoint> { ["A"] = new(0, 0), ["B"] = new(4, 0), ["C"] = new(4, 4), ["D"] = new(0, 4) };
        var pairs = new Dictionary<SuperDropPairKey, double>();
        foreach (var a in all.Keys) foreach (var b in all.Keys) if (string.CompareOrdinal(a, b) < 0) pairs[new SuperDropPairKey(a, b)] = all[a].DistanceTo(all[b]);
        var anchors = new Dictionary<string, double> { ["B"] = 0.25, ["D"] = 0.5 };
        var ids = new[] { "B", "C", "D" };
        var o = SuperDropLayout.Arrange("A", ids, pairs, new Dictionary<string, SuperDropMetrePoint>(), anchors);
        Assert.Equal(3, o.Count);
        Assert.True(Math.Abs(SuperDropLayout.Place(o["B"]).Angle - 0.25) < 0.01);
        Assert.True(Math.Abs(SuperDropLayout.Place(o["D"]).Angle - 0.5) < 0.01);
        var again = SuperDropLayout.Arrange("A", ids, pairs, o, new Dictionary<string, double>());
        foreach (var id in ids) Assert.True(Near(again[id], o[id], 1e-3));
        Assert.True(o["B"].Length < o["C"].Length);
        var island = SuperDropLayout.Arrange("A", ["B", "X"], new Dictionary<SuperDropPairKey, double> { [new("A", "B")] = 3 }, new Dictionary<string, SuperDropMetrePoint>(), new Dictionary<string, double>());
        Assert.False(island.ContainsKey("X"));
        Assert.True(island.ContainsKey("B"));
    }

    [Fact]
    public void NearMessagesAreTakenOnlyAsSaid()
    {
        foreach (var row in SuperDropSamples.Section(File, "near"))
        {
            var message = row.GetProperty("message");
            var size = System.Text.Encoding.UTF8.GetByteCount(message.GetRawText());
            Assert.Equal(row.GetProperty("valid").GetBoolean(), SuperDropNearRules.Parse(message, size) is not null);
        }
    }

    [Fact]
    public void HelloSignalMembersAreReadLeniently()
    {
        var key = SuperDropSignal.MakeKey();
        var hello = JsonDocument.Parse($"{{\"t\":\"hello\",\"sig\":1,\"sk\":\"{SuperDropSignal.Hex(key)}\",\"be\":7,\"bt\":[\"{new string('a', 24)}\",\"{new string('b', 24)}\"]}}").RootElement;
        var s = SuperDropHelloSignal.Parse(hello);
        Assert.True(s.SignalLine);
        Assert.Equal(key, s.Key);
        Assert.Equal(7ul, s.Epoch);
        Assert.Equal(2, s.Tokens!.Count);
        var bad = JsonDocument.Parse("{\"t\":\"hello\",\"sig\":2,\"sk\":\"ABC\",\"be\":3,\"bt\":[\"zz\",\"yy\"]}").RootElement;
        Assert.True(SuperDropHelloSignal.Parse(bad).IsEmpty);
    }

    private sealed class MemoryFile : ISuperDropSignalFile
    {
        public byte[]? Data;
        public byte[]? Read() => Data;
        public void Write(byte[] data) => Data = data;
    }

    [Fact]
    public void TheSignalKeyStore()
    {
        var file = new MemoryFile();
        var store = new SuperDropSignalStore(file);
        Assert.Null(store.OwnIfAny());
        var first = store.Own();
        Assert.Equal(32, first.Length);
        Assert.Equal(first, store.Own());
        Assert.Equal(first, new SuperDropSignalStore(file).Own());
        var second = store.RotateOwn();
        Assert.NotEqual(first, second);
        store.SetHeld("A", first);
        store.SetHeld("B", second);
        Assert.Equal(2, store.Held().Count);
        store.Forget("A");
        Assert.Equal(["B"], store.Held().Keys);
        var withdrawn = store.Withdraw("B");
        Assert.Empty(store.Held());
        Assert.NotEqual(second, withdrawn);
        Assert.Equal(withdrawn, store.Own());
        store.SetHeld("C", first);
        store.KeepOnly(new HashSet<string>());
        Assert.Empty(store.Held());
        file.Data = "not json"u8.ToArray();
        Assert.Empty(new SuperDropSignalStore(file).Held());
        Assert.Null(SuperDropSignalKeys.Parse("nope"));
        Assert.Null(SuperDropSignalKeys.Parse(new string('A', 64)));
    }

    [Fact]
    public void HandOverRules()
    {
        Assert.True(SuperDropSignalHandOver.MaySendKey(true, false));
        Assert.False(SuperDropSignalHandOver.MaySendKey(false, false));
        Assert.False(SuperDropSignalHandOver.MaySendKey(true, true));
        Assert.False(SuperDropSignalHandOver.MayStoreKey(false));
        Assert.False(SuperDropSignalHandOver.MayTellTokens(true, false, false));
        Assert.False(SuperDropSignalHandOver.MayTellTokens(true, true, true));
        Assert.True(SuperDropSignalHandOver.MayTellTokens(true, true, false));
    }

    [Fact]
    public void TokensAreComparedInConstantTime()
    {
        var a = SuperDropSignal.Advertisement(new byte[32], 5);
        var last = (byte[])a.Clone(); last[^1] ^= 1;
        Assert.True(SuperDropSignal.EqualInConstantTime(a, a));
        Assert.False(SuperDropSignal.EqualInConstantTime(a, last));
        Assert.False(SuperDropSignal.EqualInConstantTime(a, a[..^1]));
    }
}
