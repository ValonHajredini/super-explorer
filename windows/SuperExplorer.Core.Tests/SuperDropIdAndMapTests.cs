using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

public class SuperDropIdAndMapTests
{
    private static SuperDropId Id(string text) { Assert.True(SuperDropId.TryParse(text, out var id)); return id!; }

    [Fact]
    public void EveryIdVector()
    {
        foreach (var v in SuperDropSamples.Section("ids.json", "vectors"))
        {
            var key = SuperDropSamples.Hex(v.GetProperty("public_key_x963_hex").GetString()!);
            var id = SuperDropId.FromPublicKey(key);
            Assert.NotNull(id);
            Assert.Equal(v.GetProperty("id").GetString(), id!.Text);
            Assert.Equal(v.GetProperty("short_id").GetString(), id.Short);
            Assert.Equal(v.GetProperty("instance_name").GetString(), id.InstanceName);
            Assert.Equal(v.GetProperty("id_bytes_hex").GetString(), Convert.ToHexString(id.Bytes).ToLowerInvariant());
        }
    }

    [Fact]
    public void EveryParseVector()
    {
        foreach (var v in SuperDropSamples.Section("ids.json", "parse"))
            Assert.Equal(v.GetProperty("valid").GetBoolean(), SuperDropId.TryParse(v.GetProperty("text").GetString(), out _));
    }

    [Fact]
    public void EveryInstanceNameVector()
    {
        foreach (var v in SuperDropSamples.Section("ids.json", "instance_names"))
        {
            var expected = v.GetProperty("id");
            var parsed = SuperDropId.ParseInstanceName(v.GetProperty("text").GetString());
            Assert.Equal(expected.ValueKind == JsonValueKind.Null ? null : expected.GetString(), parsed?.Text);
        }
    }

    [Fact]
    public void EveryIdenticonVector()
    {
        foreach (var v in SuperDropSamples.Section("identicon.json", "vectors"))
        {
            var icon = new SuperDropIdenticon(Id(v.GetProperty("id").GetString()!));
            Assert.Equal(v.GetProperty("rows").EnumerateArray().Select(r => r.GetString()).ToList(), icon.Rows);
            Assert.Equal(v.GetProperty("hue_index").GetInt32(), icon.HueIndex);
            Assert.Equal(v.GetProperty("hue_name").GetString(), icon.HueName);
        }
    }

    [Fact]
    public void EveryChosenColourVector()
    {
        var first = SuperDropSamples.Section("identicon.json", "vectors")[0].GetProperty("rows").EnumerateArray().Select(r => r.GetString()).ToList();
        foreach (var v in SuperDropSamples.Section("identicon.json", "chosen"))
        {
            var id = Id(v.GetProperty("id").GetString()!);
            var plain = new SuperDropIdenticon(id);
            var icon = new SuperDropIdenticon(id, v.GetProperty("chosen").GetString());
            Assert.Equal(plain.Rows, icon.Rows);
            Assert.Equal(v.GetProperty("rows_equal_vector").GetBoolean(), icon.Rows.SequenceEqual(first!));
            var drawn = v.GetProperty("drawn_hue_name");
            if (drawn.ValueKind == JsonValueKind.Null) Assert.Equal(plain.HueName, icon.DrawnHueName);
            else
            {
                Assert.Equal(drawn.GetString(), icon.DrawnHueName);
                Assert.Equal(v.GetProperty("drawn_hue_index").GetInt32(), icon.DrawnHueIndex);
            }
        }
    }

    private static SuperDropId Letter(char c) => SuperDropId.FromBytes(Enumerable.Repeat((byte)c, 20).ToArray());

    [Fact]
    public void EverySlotScenario()
    {
        foreach (var s in SuperDropSamples.Section("slots.json", "scenarios"))
        {
            var book = new SuperDropPeerBook(Letter('Z'));
            foreach (var e in s.GetProperty("events").EnumerateArray().Select(x => x.GetString()!))
            {
                var parts = e.Split(' ');
                var id = Letter(parts[1][0]);
                if (parts[0] == "add") book.Upsert(SuperDropHello.Create(id, parts[1], SuperDropOS.Mac));
                else book.Remove(id);
            }
            foreach (var p in s.GetProperty("slots").EnumerateObject())
                Assert.Equal(p.Value.GetInt32(), book.Peer(Letter(p.Name[0]))!.Slot);
            if (s.TryGetProperty("rings", out var rings))
                foreach (var p in rings.EnumerateObject())
                {
                    var pos = SuperDropMapSlots.Position(book.Peer(Letter(p.Name[0]))!.Slot);
                    Assert.Equal(p.Value[0].GetInt32(), pos.Ring);
                    Assert.Equal(p.Value[1].GetInt32(), pos.Index);
                }
        }
    }

    [Fact]
    public void EverySlotAngle()
    {
        foreach (var (key, value) in SuperDropSamples.Properties("slots.json", "angles"))
            Assert.Equal(value.GetDouble(), SuperDropMapSlots.Angle(int.Parse(key)), 9);
    }

    [Fact]
    public void EveryCloneCase()
    {
        foreach (var c in SuperDropSamples.Section("clone.json", "cases"))
        {
            string? Get(string n) => c.GetProperty(n).ValueKind == JsonValueKind.Null ? null : c.GetProperty(n).GetString();
            var verdict = SuperDropCloneRule.Decide(c.GetProperty("has_key").GetBoolean(), Get("stored"), Get("current"));
            Assert.Equal(c.GetProperty("verdict").GetString(), verdict switch { SuperDropCloneRule.Verdict.MakeNew => "make-new", SuperDropCloneRule.Verdict.Keep => "keep", _ => "cloned" });
        }
    }

    [Fact]
    public void TheBookHoldsAtMostAHundredComputersAndOneServicePerId()
    {
        var me = Letter('Z');
        var book = new SuperDropPeerBook(me);
        for (var i = 0; i < 150; i++)
            book.Upsert(SuperDropHello.Create(SuperDropId.FromBytes(Enumerable.Range(0, 20).Select(b => (byte)(b == 0 ? i : b == 1 ? 9 : 0)).ToArray()), "n" + i, SuperDropOS.Mac));
        Assert.Equal(100, book.Count);
        var first = book.Ordered[0];
        Assert.Equal(SuperDropPeerChangeKind.Unchanged, book.Upsert(first.Hello).Kind);
        Assert.Equal(SuperDropPeerChangeKind.Updated, book.Upsert(first.Hello with { Name = "renamed" }).Kind);
        Assert.Equal(0, first.Slot);
        Assert.Equal(SuperDropPeerChangeKind.Unchanged, book.Upsert(SuperDropHello.Create(me, "me", SuperDropOS.Mac)).Kind);
    }

    [Fact]
    public void AGreyComputerKeepsItsPlaceAndComesBackNormal()
    {
        var book = new SuperDropPeerBook(Letter('Z'));
        var a = SuperDropHello.Create(Letter('A'), "A", SuperDropOS.Mac);
        book.Upsert(a);
        var seen = DateTimeOffset.UnixEpoch;
        Assert.Equal(SuperDropPeerChangeKind.Updated, book.MarkOffline(a, seen).Kind);
        Assert.True(book.Peer(a.Id)!.IsOffline);
        Assert.Equal(SuperDropPeerChangeKind.Unchanged, book.MarkOffline(a, seen).Kind);
        Assert.Equal(SuperDropPeerChangeKind.Updated, book.Upsert(a).Kind);
        Assert.False(book.Peer(a.Id)!.IsOffline);
        Assert.Equal(0, book.Peer(a.Id)!.Slot);
    }
}
