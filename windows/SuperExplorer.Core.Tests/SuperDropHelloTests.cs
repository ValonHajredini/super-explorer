using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

public class SuperDropHelloTests
{
    private static string? Str(JsonElement e, string name) =>
        e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    private static string NameOf(JsonElement expect)
    {
        if (expect.TryGetProperty("n_codepoints", out var cps) && cps.ValueKind == JsonValueKind.Array)
            return string.Concat(cps.EnumerateArray().Select(c => char.ConvertFromUtf32(c.GetInt32())));
        return expect.GetProperty("n").GetString()!;
    }

    private static void CheckDecode(string file, string section)
    {
        foreach (var v in SuperDropSamples.Section(file, section))
        {
            var name = v.GetProperty("name").GetString();
            var expect = v.GetProperty("expect");
            var reading = SuperDropHello.Decode(SuperDropSamples.Hex(v.GetProperty("txt_hex").GetString()!));
            if (expect.TryGetProperty("result", out var result) && result.GetString() == "rejected")
            {
                Assert.True(reading.Rejection is not null, name);
                Assert.Equal(expect.GetProperty("reason").GetString(), reading.Rejection!.Value.Reason());
                continue;
            }
            Assert.True(reading.Hello is not null, name + ": " + reading.Rejection);
            var h = reading.Hello!;
            Assert.Equal(expect.GetProperty("id").GetString(), h.Id.Text);
            if (expect.TryGetProperty("v", out var ver)) Assert.Equal(ver.GetInt32(), h.Version);
            if (expect.TryGetProperty("n", out _)) Assert.Equal(NameOf(expect), h.Name);
            if (expect.TryGetProperty("os", out var os)) Assert.Equal(os.GetString(), h.OS.Token);
            if (expect.TryGetProperty("md", out var md)) Assert.Equal(md.ValueKind == JsonValueKind.Null ? null : md.GetString(), h.Model);
            if (expect.TryGetProperty("c", out var c)) Assert.Equal(c.ValueKind == JsonValueKind.Null ? null : c.GetString(), h.Colour);
            if (expect.TryGetProperty("av", out var av)) Assert.Equal(av.ValueKind == JsonValueKind.Null ? null : av.GetString(), h.AppVersion);
            if (expect.TryGetProperty("vmin", out var vmin)) Assert.Equal(vmin.GetInt32(), h.OldestVersion);
        }
    }

    private static void CheckEncode(string file, string section)
    {
        foreach (var v in SuperDropSamples.Section(file, section))
        {
            var name = v.GetProperty("name").GetString();
            var h = v.GetProperty("hello");
            Assert.True(SuperDropId.TryParse(Str(h, "id"), out var id));
            var visibility = Str(h, "vis") == "trusted" ? SuperDropWireVisibility.TrustedOnly : SuperDropWireVisibility.Everyone;
            var hello = SuperDropHello.Create(id!, h.GetProperty("n").GetString()!, new SuperDropOS(h.GetProperty("os").GetString()!), Str(h, "md"),
                visibility, Str(h, "c"), Str(h, "av"), h.TryGetProperty("vmin", out var vmin) ? vmin.GetInt32() : 1, h.GetProperty("v").GetInt32());
            Assert.Equal(v.GetProperty("txt_hex").GetString(), Convert.ToHexString(hello.ToTxt()).ToLowerInvariant());
            _ = name;
        }
    }

    [Fact] public void EveryDecodeVector() => CheckDecode("txt.json", "decode");
    [Fact] public void EveryColourDecodeVector() => CheckDecode("txt.json", "colour_decode");
    [Fact] public void EveryAppVersionDecodeVector() => CheckDecode("txt.json", "av_decode");
    [Fact] public void EveryEncodeVector() => CheckEncode("txt.json", "encode");
    [Fact] public void EveryColourEncodeVector() => CheckEncode("txt.json", "colour_encode");
    [Fact] public void EveryAppVersionEncodeVector() => CheckEncode("txt.json", "av_encode");

    [Fact]
    public void TheWrittenRecordIsReadBackAsItWasMeant()
    {
        var id = SuperDropId.FromBytes(Enumerable.Range(1, 20).Select(i => (byte)i).ToArray());
        var hello = SuperDropHello.Create(id, "  Anna\u202e Studio\t", SuperDropOS.Windows, "Laptop", colour: "TEAL", appVersion: "1.2.3");
        var read = SuperDropHello.Decode(hello.ToTxt()).Hello!;
        Assert.Equal("Anna Studio", read.Name);
        Assert.Equal("teal", read.Colour);
        Assert.Equal("1.2.3", read.AppVersion);
        Assert.Equal(SuperDropDeviceKind.Laptop, read.DeviceKind);
    }

    [Fact]
    public void ANameIsCutOnACharacterBoundary()
    {
        var name = new string('é', 40); // 2 bytes each
        var wire = SuperDropName.ForWire(name);
        Assert.Equal(31, wire.Length);
        Assert.True(System.Text.Encoding.UTF8.GetByteCount(wire) <= 63);
        Assert.Equal("Computer", SuperDropName.ForWire("\u202e\u2066 "));
    }

    [Fact]
    public void NothingEverThrowsOnGarbage()
    {
        var rnd = new Random(7);
        for (var i = 0; i < 2000; i++)
        {
            var bytes = new byte[rnd.Next(0, 300)];
            rnd.NextBytes(bytes);
            _ = SuperDropHello.Decode(bytes);
        }
    }
}
