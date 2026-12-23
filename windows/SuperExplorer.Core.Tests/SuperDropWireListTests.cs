using System.Text;
using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

/// <summary>Names (§11), the list (§9.10), Mac data and links (§12) against <c>names.json</c>, <c>paths.json</c> and <c>macdata.json</c>.</summary>
public class SuperDropWireListTests
{
    private const string Id = "0123456789abcdef0123456789abcdef";

    private static SuperDropSystem SystemOf(JsonElement v) => v.GetProperty("system").GetString() == "windows" ? SuperDropSystem.Windows : SuperDropSystem.Mac;

    /// <summary>The wire form of a sample's entries as one list message, decoded the way a receiver does.</summary>
    internal static (IReadOnlyList<SuperDropEntry>? Entries, SuperDropMessageError? Error) Decode(JsonElement entries)
    {
        var json = "{\"t\":\"list\",\"id\":\"" + Id + "\",\"part\":0,\"entries\":" + entries.GetRawText() + ",\"last\":true}";
        var decoded = SuperDropMessages.Decode(Encoding.UTF8.GetBytes(json));
        return decoded.IsOk ? (((SuperDropMessage.ListPart)decoded.Message!).Entries, null) : (null, decoded.Error);
    }

    internal static SuperDropMessage.Offer OfferFor(IReadOnlyList<SuperDropEntry> entries)
    {
        var tops = entries.Where(e => !e.Path.Contains('/')).ToList();
        return new SuperDropMessage.Offer(Id, entries.Count(e => e.Kind == SuperDropEntryKind.File), entries.Count(e => e.Kind == SuperDropEntryKind.Folder),
            entries.Sum(e => e.StreamSize), tops.Count,
            tops.Take(20).Select(e => new SuperDropOfferItem(e.Path, e.Kind == SuperDropEntryKind.Folder)).ToList());
    }

    /// <summary>The entries of a names / paths sample as the Swift tests build them: no wire decoding, a file with no size says 1.</summary>
    internal static List<SuperDropEntry> Direct(JsonElement entries) => entries.EnumerateArray().Select(e =>
        new SuperDropEntry(e.GetProperty("p").GetString()!,
            e.TryGetProperty("d", out var d) && d.GetBoolean() ? SuperDropEntryKind.Folder : SuperDropEntryKind.File,
            e.TryGetProperty("s", out var s) ? s.GetInt64() : 1)).ToList();

    internal static (SuperDropList? List, string? Refusal) CheckDirect(JsonElement entries, SuperDropSystem system, int destinationLength = 0)
    {
        var list = Direct(entries);
        var checker = new SuperDropList(OfferFor(list), SuperDropNameRules.For(system), destinationLength);
        var refusal = checker.Add(0, list, true);
        return refusal is null ? (checker, null) : (null, refusal.ToString());
    }

    /// <summary>Runs a whole list through the decoder and the checker; null = accepted.</summary>
    internal static (SuperDropList? List, string? Refusal) Check(JsonElement entries, SuperDropSystem system, int destinationLength = 0)
    {
        var (list, error) = Decode(entries);
        if (list is null) return (null, "message:" + error!.Kind);
        var checker = new SuperDropList(OfferFor(list), SuperDropNameRules.For(system), destinationLength);
        var refusal = checker.Add(0, list, true);
        return refusal is null ? (checker, null) : (null, refusal.ToString());
    }

    [Fact]
    public void EveryComponentBecomesWhatTheSampleSays()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("names.json", "components"))
        {
            var rules = SuperDropNameRules.For(SystemOf(v));
            var (name, changed) = rules.Component(v.GetProperty("input").GetString()!, v.GetProperty("topLevel").GetBoolean());
            Assert.True(v.GetProperty("output").GetString() == name, v.GetProperty("name").GetString());
            Assert.Equal(v.GetProperty("changed").GetBoolean(), changed);
            count++;
        }
        Assert.Equal(150, count);
    }

    [Fact]
    public void EveryNumberedNameIsTheSamples()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("names.json", "numbers"))
        {
            var rules = SuperDropNameRules.For(SystemOf(v));
            Assert.Equal(v.GetProperty("output").GetString(),
                rules.Numbered(v.GetProperty("name").GetString()!, v.GetProperty("n").GetInt32(), v.GetProperty("isFolder").GetBoolean()));
            count++;
        }
        Assert.Equal(24, count);
    }

    [Fact]
    public void EveryNameListIsWrittenAndReportedAsTheSampleSays()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("names.json", "lists"))
        {
            var name = v.GetProperty("name").GetString()!;
            var (list, refusal) = CheckDirect(v.GetProperty("entries"), SystemOf(v), v.GetProperty("destinationLength").GetInt32());
            Assert.True(list is not null, name + ": " + refusal);
            var written = v.GetProperty("written").EnumerateArray().Select(e => e.GetString()).ToList();
            var changed = v.GetProperty("changed").EnumerateArray().Select(e => e.GetBoolean()).ToList();
            Assert.Equal(written.Count, list!.Count);
            for (var i = 0; i < written.Count; i++)
            {
                Assert.True(written[i] == list.Planned(i).WrittenPath, name + " entry " + i);
                Assert.Equal(changed[i], list.Planned(i).Changed);
            }
            Assert.Equal(changed.Count(c => c), list.ChangedCount);
            count++;
        }
        Assert.Equal(40, count);
    }

    [Fact]
    public void EveryGoodPathListIsAcceptedWithTheMacRules()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("paths.json", "ok"))
        {
            var name = v.GetProperty("name").GetString()!;
            var (list, refusal) = CheckDirect(v.GetProperty("entries"), SuperDropSystem.Mac);
            Assert.True(list is not null, name + ": " + refusal);
            var cleaned = v.GetProperty("cleaned").EnumerateArray().Select(e => e.GetString()).ToList();
            var changed = v.GetProperty("changed").EnumerateArray().Select(e => e.GetBoolean()).ToList();
            for (var i = 0; i < cleaned.Count; i++)
            {
                Assert.True(cleaned[i] == list!.Planned(i).WrittenPath, name + " " + i);
                Assert.Equal(changed[i], list.Planned(i).Changed);
            }
            count++;
        }
        Assert.Equal(29, count);
    }

    [Fact]
    public void EveryHostilePathListIsRefusedWhole()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("paths.json", "refused"))
        {
            var name = v.GetProperty("name").GetString()!;
            var (list, refusal) = CheckDirect(v.GetProperty("entries"), SuperDropSystem.Mac);
            Assert.True(list is null, name);
            var expected = v.GetProperty("why").GetString() switch
            {
                "absolute" => "Absolute", "control" => "Control", "dot" => "Dot", "duplicate" => "Duplicate", "empty" => "Empty",
                "empty component" => "EmptyComponent", "parent is a file" => "ParentIsFile", "parent missing" => "ParentMissing", "path too long" => "PathTooLong",
                var other => throw new InvalidOperationException(other),
            };
            Assert.Equal(expected, refusal);
            count++;
        }
        Assert.Equal(21, count);
    }

    [Fact]
    public void EveryMacDataListIsAcceptedOrRefusedLikeTheSample()
    {
        var ok = 0;
        foreach (var v in SuperDropSamples.Properties("macdata.json", "lists").Where(p => p.Key == "ok").SelectMany(p => p.Value.EnumerateArray()))
        {
            var name = v.GetProperty("name").GetString()!;
            var (list, refusal) = Check(v.GetProperty("entries"), SuperDropSystem.Mac);
            Assert.True(list is not null, name + ": " + refusal);
            Assert.Equal(v.GetProperty("links").GetInt32(), list!.LinkCount);
            Assert.Equal(v.GetProperty("files").GetInt32(), list.FileCount);
            Assert.Equal(v.GetProperty("folders").GetInt32(), list.FolderCount);
            ok++;
        }
        Assert.Equal(5, ok);
        var refused = 0;
        foreach (var v in SuperDropSamples.Properties("macdata.json", "lists").Where(p => p.Key == "refused").SelectMany(p => p.Value.EnumerateArray()))
        {
            var (list, _) = Check(v.GetProperty("entries"), SuperDropSystem.Mac);
            Assert.True(list is null, v.GetProperty("name").GetString());
            refused++;
        }
        Assert.Equal(22, refused);
    }

    private static string Base64(byte[] b) => Convert.ToBase64String(b);

    [Fact]
    public void EveryMacDataObjectDecodesToWhatTheSampleSays()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Properties("macdata.json", "macdata").Where(p => p.Key == "ok").SelectMany(p => p.Value.EnumerateArray()))
        {
            var name = v.GetProperty("name").GetString()!;
            var node = SuperDropJson.Parse(Encoding.UTF8.GetBytes(v.GetProperty("m").GetRawText()));
            var mac = SuperDropMacCodec.Decode(node, false, false);
            Assert.True(mac is not null, name);
            var d = v.GetProperty("decoded");
            Assert.Equal(d.TryGetProperty("created", out var c) ? c.GetInt64() : (long?)null, mac!.Created);
            Assert.Equal(d.TryGetProperty("modified", out var m) ? m.GetInt64() : (long?)null, mac.Modified);
            Assert.Equal(d.TryGetProperty("mode", out var mo) ? mo.GetInt32() : (int?)null, mac.Mode);
            Assert.Equal(d.TryGetProperty("flags", out var f) ? f.GetInt32() : 0, mac.Flags);
            Assert.Equal(d.TryGetProperty("macName", out var n) ? n.GetString() : null, mac.TrueName);
            var attrs = d.TryGetProperty("attributes", out var a) ? a.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetString()!) : [];
            Assert.Equal(attrs.OrderBy(p => p.Key, StringComparer.Ordinal), mac.Small.ToDictionary(p => p.Key, p => Base64(p.Value)).OrderBy(p => p.Key, StringComparer.Ordinal));
            var big = d.TryGetProperty("big", out var b) ? b.EnumerateArray().Select(e => (e.GetProperty("n").GetString()!, e.GetProperty("s").GetInt64())).ToList() : [];
            Assert.Equal(big, mac.Big.Select(x => (x.Name, x.Size)).ToList());
            // and it writes the same object back (the order of the members is ours; the meaning is the sample's)
            var back = SuperDropMacCodec.Decode(SuperDropJson.Parse(Encoding.UTF8.GetBytes(SuperDropMacCodec.Json(mac))), false, false);
            Assert.Equal(SuperDropMacCodec.Json(mac), SuperDropMacCodec.Json(back!));
            count++;
        }
        Assert.Equal(7, count);
    }

    [Fact]
    public void EveryRefusedMacDataObjectIsRefused()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Properties("macdata.json", "macdata").Where(p => p.Key == "refused").SelectMany(p => p.Value.EnumerateArray()))
        {
            var node = SuperDropJson.Parse(Encoding.UTF8.GetBytes(v.GetProperty("m").GetRawText()));
            Assert.Null(SuperDropMacCodec.Decode(node, false, false));
            count++;
        }
        Assert.Equal(10, count);
    }

    [Fact]
    public void TheDenyListAndTheNameRuleAreTheSamples()
    {
        foreach (var v in SuperDropSamples.Properties("macdata.json", "names").Where(p => p.Key == "denied").SelectMany(p => p.Value.EnumerateArray()))
            Assert.True(SuperDropMacRules.IsDenied(v.GetString()!), v.GetString());
        foreach (var v in SuperDropSamples.Properties("macdata.json", "names").Where(p => p.Key == "kept").SelectMany(p => p.Value.EnumerateArray()))
        {
            Assert.False(SuperDropMacRules.IsDenied(v.GetString()!), v.GetString());
            Assert.True(SuperDropMacRules.IsValidName(v.GetString()!), v.GetString());
        }
        foreach (var v in SuperDropSamples.Properties("macdata.json", "names").Where(p => p.Key == "invalid").SelectMany(p => p.Value.EnumerateArray()))
            Assert.False(SuperDropMacRules.IsValidName(v.GetString()!), v.GetString());
    }

    [Fact]
    public void EveryModeIsTheSamples()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("macdata.json", "modes"))
        {
            int? sent = v.GetProperty("sent").ValueKind == JsonValueKind.Null ? null : v.GetProperty("sent").GetInt32();
            Assert.Equal(v.GetProperty("written").GetInt32(), SuperDropMacRules.SafeMode(sent, v.GetProperty("folder").GetBoolean()));
            count++;
        }
        Assert.Equal(14, count);
    }

    [Fact]
    public void EveryLinkRuleVectorIsTheSamples()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section("macdata.json", "linkRule"))
        {
            var table = v.GetProperty("links").EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetString()!);
            var target = v.GetProperty("target").GetString()!;
            table[v.GetProperty("path").GetString()!] = target;   // the table of a transfer holds the link under test too
            var links = table.ToDictionary(p => SuperDropLinkRules.Key(p.Key.Split('/')), p => p.Value);
            var path = v.GetProperty("path").GetString()!.Split('/');
            var verdict = SuperDropLinkRules.IsWellFormed(target) && SuperDropLinkRules.IsSafe(path, target, links);
            Assert.True(v.GetProperty("safe").GetBoolean() == verdict, v.GetProperty("name").GetString());
            count++;
        }
        Assert.Equal(19, count);
    }

    [Fact]
    public void EveryStreamDocumentIsReadOrIgnoredLikeTheSample()
    {
        var ok = 0;
        foreach (var v in SuperDropSamples.Properties("macdata.json", "stream").Where(p => p.Key == "ok").SelectMany(p => p.Value.EnumerateArray()))
        {
            var name = v.GetProperty("name").GetString()!;
            var s = SuperDropMacStream.Decode(Encoding.UTF8.GetBytes(v.GetProperty("text").GetString()!));
            Assert.True(s is not null, name);
            var d = v.GetProperty("decoded");
            Assert.Equal(d.TryGetProperty("created", out var c) ? c.GetInt64() : (long?)null, s!.Mac.Created);
            Assert.Equal(d.TryGetProperty("modified", out var m) ? m.GetInt64() : (long?)null, s.Mac.Modified);
            Assert.Equal(d.TryGetProperty("mode", out var mo) ? mo.GetInt32() : (int?)null, s.Mac.Mode);
            Assert.Equal(d.TryGetProperty("link", out var l) ? l.GetString() : null, s.Link);
            Assert.Equal(d.TryGetProperty("macName", out var n) ? n.GetString() : null, s.Mac.TrueName);
            var attrs = d.TryGetProperty("attributes", out var a) ? a.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetString()!) : [];
            Assert.Equal(attrs.OrderBy(p => p.Key, StringComparer.Ordinal), s.Values.ToDictionary(p => p.Key, p => Base64(p.Value)).OrderBy(p => p.Key, StringComparer.Ordinal));
            // what is written reads back as the same stream
            var again = SuperDropMacStream.Decode(s.Encode())!;
            Assert.Equal(s.Encode(), again.Encode());
            ok++;
        }
        Assert.Equal(5, ok);
        var refused = 0;
        foreach (var v in SuperDropSamples.Properties("macdata.json", "stream").Where(p => p.Key == "refused").SelectMany(p => p.Value.EnumerateArray()))
        {
            Assert.Null(SuperDropMacStream.Decode(Encoding.UTF8.GetBytes(v.GetProperty("text").GetString()!)));
            refused++;
        }
        Assert.Equal(2, refused);
    }

    [Fact]
    public void AStreamWriteMatchesTheExactTextOfTheRuleBook()
    {
        var stream = new SuperDropMacStream(new SuperDropMacData { Created = 1, Modified = 2, Mode = 493, Flags = 1, TrueName = "Icon\r" },
            new Dictionary<string, byte[]> { ["user.a"] = [0x31] }, "A");
        Assert.Equal("{\"v\":1,\"c\":1,\"t\":2,\"o\":493,\"f\":1,\"a\":{\"user.a\":\"MQ==\"},\"l\":\"A\",\"n\":\"Icon\\r\"}", Encoding.UTF8.GetString(stream.Encode()));
    }

    [Fact]
    public void ControlsAndOverridesInANameGoAndTheNameNeverGetsLongerThanItsLimit()
    {
        var random = new Random(7);
        foreach (var system in new[] { SuperDropSystem.Mac, SuperDropSystem.Windows })
        {
            var rules = SuperDropNameRules.For(system);
            for (var i = 0; i < 2000; i++)
            {
                var chars = new StringBuilder();
                for (var k = random.Next(0, 300); k > 0; k--) chars.Append(char.ConvertFromUtf32(random.Next(4) == 0 ? random.Next(0x20, 0x3000) : random.Next(0x20, 0x7F)));
                var (name, _) = rules.Component(chars.ToString(), random.Next(2) == 0);
                Assert.True(rules.Length(name) <= 255);
                Assert.NotEmpty(name);
                if (system == SuperDropSystem.Windows) Assert.DoesNotContain('/', name);
                if (system == SuperDropSystem.Windows) Assert.False(name.EndsWith('.') || name.EndsWith(' '));
            }
        }
    }
}
