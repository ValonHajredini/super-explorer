using System.Diagnostics;
using System.Text;
using SuperExplorer.Core;
using Xunit;

namespace SuperExplorer.Core.Tests;

public class TypeSelectTests
{
    private static int? First(string typed, params string[] names) => NameFolding.FirstMatch(names.Length, typed, i => names[i]);
    private static int? Nearest(string typed, params string[] names) => NameFolding.NearestMatch(names.Length, typed, i => names[i]);

    [Fact]
    public void AcceptsNamesCharactersOnly()
    {
        Assert.True(TypeSelect.Accepts("a", false));
        Assert.True(TypeSelect.Accepts("é", false));
        Assert.True(TypeSelect.Accepts(".", false));
        Assert.False(TypeSelect.Accepts("\r", true));
        Assert.False(TypeSelect.Accepts("\t", true));
        Assert.False(TypeSelect.Accepts("\u0001", true)); // Ctrl+A
        Assert.False(TypeSelect.Accepts("\b", true));
        Assert.False(TypeSelect.Accepts("", true));
        Assert.False(TypeSelect.Accepts(null, true));
    }

    [Fact]
    public void ASpaceIsPartOfTheNameOnlyOnceAWordIsUnderWay()
    {
        Assert.False(TypeSelect.Accepts(" ", false));
        Assert.True(TypeSelect.Accepts(" ", true));
    }

    [Fact]
    public void APauseStartsANewWord()
    {
        var buffer = new TypeSelectBuffer();
        Assert.Equal("h", buffer.Type("h", 10.0));
        Assert.Equal("ho", buffer.Type("o", 10.5));
        Assert.True(buffer.IsTyping(11.4));
        Assert.False(buffer.IsTyping(11.6));
        Assert.Equal("m", buffer.Type("m", 12.0));
        buffer.Reset();
        Assert.False(buffer.IsTyping(12.0));
    }

    [Fact]
    public void FirstMatchIgnoresCaseAccentsAndForm()
    {
        Assert.Equal(1, First("res", "Alpha", "Résumé.pdf"));
        Assert.Equal(1, First("res", "Alpha", "Re\u0301sume\u0301.pdf")); // decomposed
        Assert.Equal(0, First("HOME", "home.txt"));
        Assert.Null(First("zzz", "Alpha", "Beta"));
        Assert.Null(First("", "Alpha"));
        Assert.Equal(0, First("stra", "Straße"));
        Assert.Equal(0, First("strass", "Straße")); // ß = ss
    }

    [Fact]
    public void ANameThatMatchesAsTypedBeatsOneThatOnlyMatchesWithoutAccents()
    {
        Assert.Equal(0, First("resume", "resume.pdf", "résumé.pdf"));
        Assert.Equal(1, First("résumé", "resume.pdf", "résumé.pdf"));
        Assert.Equal(1, First("resume", "résumé.pdf", "resume.pdf"));
    }

    [Fact]
    public void TopOfTheListFirst() => Assert.Equal(1, First("a", "Beta", "apple", "avocado"));

    [Theory]
    [InlineData("hoem")]
    [InlineData("homx")]
    [InlineData("xome")]
    public void NearestFindsHome(string typed) => Assert.Equal(1, Nearest(typed, "Images", "Home", "Hotel"));

    [Fact]
    public void LongestSharedStartWinsFirst() => Assert.Equal(2, Nearest("hotz", "Images", "Home", "Hotel", "Zed"));

    [Fact]
    public void ALoneLetterWithNoNameTakesTheNameRightAfterItElseTheLast()
    {
        Assert.Equal(1, Nearest("x", "Alpha", "Yankee", "Zulu")); // after "x" comes Yankee
        Assert.Equal(2, Nearest("x", "Alpha", "Beta", "Gamma")); // none after: the last
    }

    [Fact]
    public void ATieOnEverythingTakesTheHigherOne() => Assert.Equal(0, Nearest("hoem", "Home", "home"));

    [Fact]
    public void AnEmptyListOrWordSelectsNothing()
    {
        Assert.Null(Nearest("a"));
        Assert.Null(Nearest("", "Alpha"));
    }

    [Fact]
    public void OnlyTheFirst32LettersCount()
    {
        var typed = new string('a', 40);
        Assert.Equal(0, Nearest(typed + "zzz", new string('a', 40), "b"));
    }

    [Fact]
    public void ANarrowedWordGivesTheSameAnswerAsAFreshOne()
    {
        string[] names = ["Alpha", "Apple", "Apricot", "Banana", "Berry", "Cherry"];
        var session = new TypeSelectSession();
        string Name(int i) => names[i];
        var typed = "";
        double time = 0;
        foreach (var letter in "apri")
        {
            typed += letter;
            time += 0.1;
            var viaSession = session.Type(letter.ToString(), time, names.Length, Name, 1);
            Assert.Equal(NameFolding.NearestMatch(names.Length, typed, Name), viaSession);
        }
        Assert.Equal(2, session.Type("c", time + 0.1, names.Length, Name, 1));
    }

    [Fact]
    public void ASpaceInAWordIsTypedASpaceAloneIsNot()
    {
        string[] names = ["my file.txt", "my notes.txt", "mz"];
        var session = new TypeSelectSession();
        Assert.Null(session.Type(" ", 1.0, names.Length, i => names[i], 1));
        Assert.Equal(0, session.Type("m", 2.0, names.Length, i => names[i], 1));
        Assert.Equal(0, session.Type("y", 2.1, names.Length, i => names[i], 1));
        Assert.Equal(0, session.Type(" ", 2.2, names.Length, i => names[i], 1));
        Assert.Equal(1, session.Type("n", 2.3, names.Length, i => names[i], 1));
        Assert.Equal(0, session.Type("m", 4.0, names.Length, i => names[i], 1)); // a pause: a new word
    }

    [Fact]
    public void AChangedListDropsTheNarrowing()
    {
        string[] first = ["aa", "ab", "ac"];
        string[] second = ["aa", "ab", "ac", "ad"];
        var session = new TypeSelectSession();
        Assert.Equal(0, session.Type("a", 1.0, 3, i => first[i], 1));
        // the list changed under the word: a longer word must not be searched from a stale start
        Assert.Equal(3, session.Type("d", 1.1, 4, i => second[i], 2));
    }

    [Fact]
    public void ASixthOfAHundredThousandNamesIsQuick()
    {
        var names = new string[100_000];
        for (var i = 0; i < names.Length; i++) names[i] = $"file-{i:D6}.txt";
        names[77_777] = "Résumé final.pdf";
        var clock = Stopwatch.StartNew();
        Assert.Equal(77_777, NameFolding.FirstMatch(names.Length, "resume", i => names[i]));
        var firstMs = clock.ElapsedMilliseconds;
        clock.Restart();
        var near = NameFolding.NearestMatch(names.Length, "fiel-0500", i => names[i]);
        var nearMs = clock.ElapsedMilliseconds;
        Assert.NotNull(near);
        Assert.True(firstMs < 300, $"prefix scan took {firstMs} ms");
        Assert.True(nearMs < 1500, $"nearest scan took {nearMs} ms");
    }

    [Fact]
    public void AMatchedPrefixAgreesWithFold()
    {
        string[] names = ["Éclair", "Ünder", "ǅ", "日本語", "a\u0308b", "😀smile", "Ørsted", "Łódź"];
        foreach (var name in names)
        foreach (var length in new[] { 1, 2, 3 })
        {
            var folded = NameFolding.Fold(name);
            if (folded.Length < length) continue;
            var typed = name.Length >= length ? name[..Math.Min(length, name.Length)] : name;
            var typedFolded = NameFolding.Fold(typed);
            if (typedFolded.Length == 0) continue;
            Assert.Equal(folded.StartsWith(typedFolded, StringComparison.Ordinal), NameFolding.HasFoldedPrefix(name, new NameFolding.Needle(typed)));
        }
    }
}
