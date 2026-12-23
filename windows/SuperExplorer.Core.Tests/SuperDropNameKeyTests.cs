using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

public class SuperDropNameKeyTests
{
    [Fact]
    public void EveryNameVectorOfPairingJson()
    {
        var vectors = SuperDropSamples.Section("pairing.json", "names");
        foreach (var v in vectors)
        {
            var a = v.GetProperty("a").GetString()!;
            var b = v.GetProperty("b").GetString()!;
            Assert.Equal(v.GetProperty("keyA").GetString(), SuperDropNameKey.Of(a));
            Assert.Equal(v.GetProperty("keyB").GetString(), SuperDropNameKey.Of(b));
            Assert.Equal(v.GetProperty("same").GetBoolean(), SuperDropNameKey.Of(a) == SuperDropNameKey.Of(b));
        }
        Assert.True(vectors.Count >= 8);
    }

    [Theory]
    [InlineData("ß.txt", "ss.txt")]
    [InlineData("ﬁle", "file")]
    [InlineData("A.txt", "a.txt")]
    [InlineData("\U00010400", "\U00010428")]
    public void FullFoldingAndAstralLetters(string a, string b) => Assert.Equal(SuperDropNameKey.Of(a), SuperDropNameKey.Of(b));
}
