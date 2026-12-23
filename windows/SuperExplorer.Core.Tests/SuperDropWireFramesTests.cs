using System.Text;
using System.Text.Json;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

/// <summary>The frames and control messages of §9, against <c>frames.json</c> (written by a separate Python script).</summary>
public class SuperDropWireFramesTests
{
    private const string File = "frames.json";

    private static SuperDropFrame ReadOne(byte[] bytes)
    {
        var reader = new SuperDropFrameReader();
        reader.Append(bytes);
        var result = reader.Next();
        Assert.Equal(SuperDropFrameStatus.Frame, result.Status);
        Assert.Equal(0, reader.PendingBytes);
        return result.Frame!;
    }

    [Fact]
    public void EveryControlFrameDecodesToItsMessageAndEncodesBack()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section(File, "control"))
        {
            var name = v.GetProperty("name").GetString()!;
            var json = v.GetProperty("json").GetString()!;
            var encodes = v.GetProperty("encodes").GetBoolean();
            var frame = ReadOne(SuperDropSamples.Hex(v.GetProperty("frame_hex").GetString()!));
            Assert.True(frame.IsControl, name);
            Assert.Equal(Encoding.UTF8.GetBytes(json), frame.Payload);
            var decoded = SuperDropMessages.Decode(frame.Payload);
            Assert.True(decoded.IsOk, name + ": " + decoded.Error);
            var message = decoded.Message!;
            var again = SuperDropMessages.EncodeText(message);
            if (encodes)
            {
                Assert.Equal(json, again);
                Assert.Equal(SuperDropSamples.Hex(v.GetProperty("frame_hex").GetString()!), SuperDropMessages.Frame(message));
            }
            else
            {
                // what this reader writes must read back as the same message
                var second = SuperDropMessages.Decode(Encoding.UTF8.GetBytes(again));
                Assert.True(second.IsOk, name);
                Assert.Equal(again, SuperDropMessages.EncodeText(second.Message!));
            }
            count++;
        }
        Assert.Equal(44, count);
    }

    [Fact]
    public void TheMessageOfEverySampleCarriesTheFieldsTheSampleSays()
    {
        foreach (var v in SuperDropSamples.Section(File, "control"))
        {
            var message = v.GetProperty("message");
            var decoded = SuperDropMessages.Decode(Encoding.UTF8.GetBytes(v.GetProperty("json").GetString()!)).Message!;
            var t = message.GetProperty("t").GetString();
            switch (decoded)
            {
                case SuperDropMessage.Hello h:
                    Assert.Equal("hello", t);
                    Assert.Equal(message.GetProperty("name").GetString(), h.Name);
                    Assert.Equal(message.GetProperty("os").GetString(), h.Os);
                    Assert.Equal(message.GetProperty("v").EnumerateArray().Select(e => e.GetInt32()), h.Versions);
                    break;
                case SuperDropMessage.Offer o:
                    Assert.Equal(message.GetProperty("id").GetString(), o.Id);
                    Assert.Equal(message.GetProperty("size").GetInt64(), o.Size);
                    break;
                case SuperDropMessage.ListPart l:
                    Assert.Equal(message.GetProperty("entries").GetArrayLength(), l.Entries.Count);
                    break;
                default:
                    Assert.False(string.IsNullOrEmpty(t));
                    break;
            }
        }
    }

    [Fact]
    public void EveryDataFrameIsWrittenAndReadAsTheSampleSays()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section(File, "data"))
        {
            var frameHex = SuperDropSamples.Hex(v.GetProperty("frame_hex").GetString()!);
            var payload = SuperDropSamples.Hex(v.GetProperty("payload_hex").GetString()!);
            var offset = v.GetProperty("offset").GetUInt64();
            Assert.Equal(frameHex, SuperDropFrame.Data(offset, payload).Encode());
            var frame = ReadOne(frameHex);
            Assert.True(frame.IsData);
            Assert.Equal(offset, frame.Offset);
            Assert.Equal(payload, frame.Payload);
            count++;
        }
        Assert.Equal(3, count);
    }

    [Fact]
    public void EveryBadFrameIsRefusedAndTheReaderStaysFinished()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section(File, "bad_frames"))
        {
            var name = v.GetProperty("name").GetString()!;
            var expected = v.GetProperty("error").GetString() switch
            {
                "badLength" => SuperDropFrameError.BadLength,
                "unknownType" => SuperDropFrameError.UnknownType,
                "badData" => SuperDropFrameError.BadData,
                var other => throw new InvalidOperationException(other),
            };
            var reader = new SuperDropFrameReader();
            reader.Append(SuperDropSamples.Hex(v.GetProperty("bytes_hex").GetString()!));
            var result = reader.Next();
            Assert.True(result.Status == SuperDropFrameStatus.Error, name);
            Assert.Equal(expected, result.Error);
            reader.Append([1, 2, 3, 4]);
            Assert.Equal(SuperDropFrameStatus.Error, reader.Next().Status);
            count++;
        }
        Assert.Equal(8, count);
    }

    [Fact]
    public void EveryBadMessageIsRefusedForTheReasonTheSampleGives()
    {
        var count = 0;
        foreach (var v in SuperDropSamples.Section(File, "bad_messages"))
        {
            var name = v.GetProperty("name").GetString()!;
            var expected = v.GetProperty("error").GetString() switch
            {
                "notJSON" => SuperDropMessageErrorKind.NotJson,
                "missing" => SuperDropMessageErrorKind.Missing,
                "invalid" => SuperDropMessageErrorKind.Invalid,
                "unknownType" => SuperDropMessageErrorKind.UnknownType,
                var other => throw new InvalidOperationException(other),
            };
            var decoded = SuperDropMessages.Decode(Encoding.UTF8.GetBytes(v.GetProperty("json").GetString()!));
            Assert.False(decoded.IsOk, name);
            Assert.Equal(expected, decoded.Error!.Kind);
            count++;
        }
        Assert.Equal(55, count);
    }

    [Fact]
    public void TheLimitsAreTheSamples()
    {
        var limits = SuperDropSamples.Load(File).GetProperty("limits");
        Assert.Equal(limits.GetProperty("max_control_bytes").GetInt32(), SuperDropFrame.MaxControlBytes);
        Assert.Equal(limits.GetProperty("max_piece_bytes").GetInt32(), SuperDropFrame.MaxPieceBytes);
        Assert.Equal(limits.GetProperty("max_length").GetInt32(), SuperDropFrame.MaxLength);
    }

    [Fact]
    public void AFrameArrivingInSingleBytesIsTheSameFrame()
    {
        foreach (var v in SuperDropSamples.Section(File, "control").Concat(SuperDropSamples.Section(File, "data")))
        {
            var bytes = SuperDropSamples.Hex(v.GetProperty("frame_hex").GetString()!);
            var reader = new SuperDropFrameReader();
            SuperDropFrame? got = null;
            for (var i = 0; i < bytes.Length; i++)
            {
                Assert.Null(got);
                reader.Append(bytes.AsSpan(i, 1));
                var r = reader.Next();
                if (r.Status == SuperDropFrameStatus.Frame) got = r.Frame;
                else Assert.Equal(SuperDropFrameStatus.NeedMore, r.Status);
            }
            Assert.NotNull(got);
        }
    }

    [Fact]
    public void TwoFramesInOneWriteComeOutInOrder()
    {
        var a = SuperDropMessages.Frame(new SuperDropMessage.Ping());
        var b = SuperDropFrame.Data(7, [1, 2, 3]).Encode();
        var reader = new SuperDropFrameReader();
        reader.Append(SuperDropFrame.EncodeBatch([SuperDropFrame.Control(Encoding.UTF8.GetBytes("{\"t\":\"ping\"}")), SuperDropFrame.Data(7, [1, 2, 3])]));
        Assert.Equal(a, reader.Next().Frame!.Encode());
        Assert.Equal(b, reader.Next().Frame!.Encode());
        Assert.Equal(SuperDropFrameStatus.NeedMore, reader.Next().Status);
    }

    [Fact]
    public void ALongLengthIsRefusedAtTheFourthByteAndNothingIsHeldForIt()
    {
        var reader = new SuperDropFrameReader();
        reader.Append([0x7F, 0xFF, 0xFF, 0xFF]);
        Assert.Equal(SuperDropFrameError.BadLength, reader.Next().Error);
        Assert.Equal(0, reader.PendingBytes);
        // a control length just over the limit is refused at the fifth byte, before any payload
        var r2 = new SuperDropFrameReader();
        r2.Append([0, 1, 0, 2, 1]);
        Assert.Equal(SuperDropFrameError.BadLength, r2.Next().Error);
    }

    [Fact]
    public void TheWriterRefusesWhatTheReaderWouldRefuse()
    {
        Assert.Throws<InvalidOperationException>(() => SuperDropFrame.Control(new byte[65537]).Encode());
        Assert.Throws<InvalidOperationException>(() => SuperDropFrame.Data(0, []).Encode());
        Assert.Equal(65537 + 4, SuperDropFrame.Control(new byte[65536]).Encode().Length);
    }

    [Theory]
    [InlineData("{\"t\":\"ping\"} ")]      // trailing space is still valid JSON whitespace: accepted
    public void WhitespaceAroundTheObjectIsFine(string json) =>
        Assert.True(SuperDropMessages.Decode(Encoding.UTF8.GetBytes(json)).IsOk);

    [Theory]
    [InlineData("\u00EF\u00BB\u00BF{\"t\":\"ping\"}")]             // byte-order mark
    [InlineData("{\"t\":\"ping\"}x")]                                // trailing text
    [InlineData("{\"t\":\"ping\"}{\"t\":\"ping\"}")]                 // two values
    [InlineData("{\"t\":\"pi\\ud800ng\"}")]                           // lone surrogate escape
    [InlineData("{\"t\":\"ping\",\"a\":{\"b\":1,\"b\":2}}")]         // duplicate at depth, even unknown
    [InlineData("{\"t\":\"ping\",\"a\":[{\"\\u0062\":1,\"b\":2}]}")] // duplicate after escapes
    public void Hostile(string text)
    {
        var bytes = text.Select(c => (byte)c).ToArray();   // the cases above are written byte per char
        Assert.False(SuperDropMessages.Decode(bytes).IsOk);
    }

    [Fact]
    public void IntegersAreStrict()
    {
        string Have(string at) => "{\"t\":\"have\",\"id\":\"0123456789abcdef0123456789abcdef\",\"next\":1,\"at\":" + at + "}";
        Assert.True(SuperDropMessages.Decode(Encoding.UTF8.GetBytes(Have("9007199254740991"))).IsOk);
        foreach (var bad in new[] { "9007199254740992", "1.0", "1e3", "0.5", "01", "true", "\"1\"", "null", "99999999999999999999" })
            Assert.False(SuperDropMessages.Decode(Encoding.UTF8.GetBytes(Have(bad))).IsOk, bad);
    }

    [Fact]
    public void NonUtf8AndDeepNestingAreRefusedWithTheOneException()
    {
        Assert.False(SuperDropMessages.Decode([0x7B, 0xC3, 0x28, 0x7D]).IsOk);
        var deep = new string('[', 100_000);
        Assert.False(SuperDropMessages.Decode(Encoding.UTF8.GetBytes(deep)).IsOk);
        Assert.False(SuperDropMessages.Decode(new byte[65537]).IsOk);
    }

    [Fact]
    public void ParsingNeverThrowsAnythingButTheRefusalOnRandomAndMutatedInput()
    {
        var random = new Random(12345);
        var seeds = SuperDropSamples.Section(File, "control").Select(v => SuperDropSamples.Hex(v.GetProperty("frame_hex").GetString()!)).ToList();
        seeds.AddRange(SuperDropSamples.Section(File, "data").Select(v => SuperDropSamples.Hex(v.GetProperty("frame_hex").GetString()!)));
        for (var round = 0; round < 6000; round++)
        {
            byte[] input;
            if (round % 3 == 0)
            {
                input = new byte[random.Next(0, 300)];
                random.NextBytes(input);
            }
            else
            {
                input = (byte[])seeds[random.Next(seeds.Count)].Clone();
                for (var m = random.Next(1, 4); m > 0 && input.Length > 0; m--) input[random.Next(input.Length)] = (byte)random.Next(256);
                if (random.Next(4) == 0) input = input[..random.Next(input.Length + 1)];
            }
            var reader = new SuperDropFrameReader();
            reader.Append(input);
            for (var i = 0; i < 64; i++)
            {
                var r = reader.Next();
                Assert.True(reader.PendingBytes <= input.Length, "the reader never holds more than it was given");
                if (r.Status != SuperDropFrameStatus.Frame) break;
                if (r.Frame!.IsControl) _ = SuperDropMessages.Decode(r.Frame.Payload);
            }
            // the same bytes as raw JSON
            _ = SuperDropMessages.Decode(input);
        }
    }

    [Fact]
    public void ALengthThatAnAttackerChoosesAllocatesNothingBeforeTheLimitIsChecked()
    {
        var before = GC.GetAllocatedBytesForCurrentThread();
        for (var i = 0; i < 1000; i++)
        {
            var reader = new SuperDropFrameReader();
            reader.Append([0xFF, 0xFF, 0xFF, 0xF0, 1]);
            Assert.Equal(SuperDropFrameStatus.Error, reader.Next().Status);
        }
        var used = GC.GetAllocatedBytesForCurrentThread() - before;
        Assert.True(used < 1000L * 4096, "allocated " + used);
    }

    [Fact]
    public void ListPartsAreSplitWithinTheirLimits()
    {
        var entries = Enumerable.Range(0, 5000).Select(i => new SuperDropEntry("dir/file-" + i + ".txt", SuperDropEntryKind.File, i)).ToList();
        var parts = SuperDropMessages.SplitList("0123456789abcdef0123456789abcdef", entries);
        Assert.True(parts.Count >= 3);
        for (var i = 0; i < parts.Count; i++)
        {
            Assert.Equal(i, parts[i].Part);
            Assert.Equal(i == parts.Count - 1, parts[i].Last);
            Assert.InRange(parts[i].Entries.Count, 1, SuperDropMessages.ListPartEntries);
            Assert.True(SuperDropMessages.Encode(parts[i]).Length <= SuperDropMessages.ListPartBytes + 200);
        }
        Assert.Equal(5000, parts.Sum(p => p.Entries.Count));
    }

    [Fact]
    public void AHelloNameIsCleanedAndCutLikeTheRuleBookSays()
    {
        Assert.Equal("Maya", SuperDropWireText.HelloName("  \u202EMay\u0007a  "));
        var cut = SuperDropWireText.HelloName(new string('é', 100));
        Assert.True(Encoding.UTF8.GetByteCount(cut) <= 63);
        Assert.Equal("", SuperDropWireText.HelloName("\u0001\u0002"));
    }
}
