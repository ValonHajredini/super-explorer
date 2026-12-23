using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Core.Tests;

public class SuperDropToastArgumentsTests
{
    private static Dictionary<string, string> Args(string action, string run = "RUN", string path = "") =>
        new() { ["action"] = action, ["transferID"] = "t1", ["run"] = run, ["path"] = path };

    [Fact]
    public void AnAnswerNeedsThisRunsValue()
    {
        Assert.Equal(new SuperDropToastDecision(SuperDropToastKind.Answer, "t1", SuperDropAnswer.Accept), SuperDropToastArguments.Decide(Args("accept"), "RUN", _ => false));
        Assert.Equal(SuperDropToastKind.OpenMap, SuperDropToastArguments.Decide(Args("accept", run: "OLD"), "RUN", _ => false).Kind);
        Assert.Equal(SuperDropToastKind.OpenMap, SuperDropToastArguments.Decide(Args("decline", run: ""), "RUN", _ => false).Kind);
        Assert.Equal(SuperDropToastKind.OpenMap, SuperDropToastArguments.Decide(Args("accept", run: ""), "", _ => false).Kind); // no value in this run: nothing is trusted
        Assert.Equal(SuperDropToastKind.Cancel, SuperDropToastArguments.Decide(Args("cancel"), "RUN", _ => false).Kind);
        Assert.Equal(SuperDropToastKind.OpenMap, SuperDropToastArguments.Decide(Args("cancel", run: "x"), "RUN", _ => false).Kind);
    }

    [Fact]
    public void ShowOpensOnlyFilesOfTheOwnHistory()
    {
        Assert.Equal(SuperDropToastKind.Show, SuperDropToastArguments.Decide(Args("show", run: "", path: @"C:\a\b.txt"), "RUN", p => p == @"C:\a\b.txt").Kind);
        Assert.Equal(SuperDropToastKind.OpenMap, SuperDropToastArguments.Decide(Args("show", run: "", path: @"C:\Windows\cmd.exe"), "RUN", _ => false).Kind);
    }

    [Fact]
    public void TheHandOverRoundTripsAndIgnoresOtherArguments()
    {
        var args = Args("accept");
        var line = SuperDropToastArguments.Encode(args);
        Assert.Equal(args, SuperDropToastArguments.Decode(["C:\\folder", line]));
        Assert.Null(SuperDropToastArguments.Decode(["C:\\folder"]));
        Assert.Null(SuperDropToastArguments.Decode([SuperDropToastArguments.HandOverMarker + "{not json"]));
    }
}
