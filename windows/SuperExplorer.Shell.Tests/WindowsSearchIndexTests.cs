using SuperExplorer.Shell;

namespace SuperExplorer.Shell.Tests;

public class WindowsSearchIndexTests
{
    [Fact]
    public void ANameQueryAsksTheFileNameOnly()
    {
        var sql = WindowsSearchIndex.Sql("it's", 10);
        Assert.Contains("System.FileName LIKE '%it''s%'", sql);
        Assert.DoesNotContain("CONTAINS", sql);
    }

    [Fact]
    public void AContentsQueryAlsoAsksTheIndexedText()
    {
        var sql = WindowsSearchIndex.Sql("needle", 10, contents: true);
        Assert.Contains("System.FileName LIKE '%needle%' OR CONTAINS('\"needle\"')", sql);
    }

    [Fact]
    public void TheQuotesOfTheQueryLanguageAreNotPartOfTheText()
    {
        Assert.Equal("a b", WindowsSearchIndex.Phrase("a\"b"));
        var sql = WindowsSearchIndex.Sql("say \"hi\"", 5, contents: true);
        Assert.Contains("CONTAINS('\"say  hi\"')", sql);
    }
}
