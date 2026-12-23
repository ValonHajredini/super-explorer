using System.Runtime.CompilerServices;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.Shell.Tests;

/// <summary>w_44 · the app outside tests is made of the real parts. These fail if the default composition goes back to a stand-in (the gap this closes: nothing was connected to anything real).</summary>
public class SuperDropCompositionTests
{
    [Fact]
    public async Task OutsideTestsTheTransportIsTheSystemsDnsSdWhateverTheFolderSays()
    {
        await using var plain = SuperDropComposition.Transport(isE2E: false, networkFolder: null);
        await using var withFolder = SuperDropComposition.Transport(isE2E: false, networkFolder: Path.GetTempPath());
        Assert.IsType<SuperDropDnsSdTransport>(plain);
        Assert.IsType<SuperDropDnsSdTransport>(withFolder); // a shared folder is a test's network, never a real run's
    }

    [Fact]
    public async Task UnderTestsItIsTheFolderOrNothing()
    {
        await using var silent = SuperDropComposition.Transport(isE2E: true, networkFolder: null);
        Assert.IsType<SuperDropSilentTransport>(silent);
        var folder = Path.Combine(Path.GetTempPath(), "se-comp-" + Guid.NewGuid().ToString("N")[..8]);
        await using var directory = SuperDropComposition.Transport(isE2E: true, networkFolder: folder);
        Assert.IsType<SuperDropDirectoryTransport>(directory);
    }

    [Fact]
    public void ARealRunNeverListensWithAPlaceholder()
    {
        Assert.False(SuperDropComposition.PlaceholderListenerAllowed(isE2E: false));
        Assert.True(SuperDropComposition.PlaceholderListenerAllowed(isE2E: true));
    }

    [Fact]
    public void TheFixedPortIsForComputersThatShowThemselves()
    {
        Assert.Equal(45871, SuperDropComposition.PreferredPort(SuperDropVisibility.Everyone));
        Assert.Equal(45871, SuperDropComposition.PreferredPort(SuperDropVisibility.Trusted));
        Assert.Null(SuperDropComposition.PreferredPort(SuperDropVisibility.Nobody));
    }

    [Fact]
    public void TheAppsServiceAsksTheCompositionAndNamesNoStandIn()
    {
        var source = File.ReadAllText(Path.Combine(AppFolder(), "Features", "SuperDrop", "SuperDropService.cs"));
        Assert.Contains("SuperDropComposition.Transport(", source);
        Assert.Contains("SuperDropComposition.PlaceholderListenerAllowed(", source);
        foreach (var standIn in new[] { "SuperDropSilentTransport", "SuperDropQuietTransport", "RealTransport", "RealListener", "new SuperDropDirectoryTransport", "new SuperDropPlaceholderListener(loopbackOnly: false" })
            Assert.DoesNotContain(standIn, source);
        // the engine's port: 45871 first outside tests, asked of the service
        Assert.Contains("SuperDropComposition.PreferredPort(", source);
        var exchanges = File.ReadAllText(Path.Combine(AppFolder(), "Features", "SuperDrop", "SuperDropExchanges.cs"));
        Assert.Contains("owner.WantedPort", exchanges);
    }

    [Theory]
    [InlineData(true, false, false, true)]   // on, nothing says anything: Windows will ask
    [InlineData(false, false, false, false)] // off: nothing to ask
    [InlineData(true, true, false, false)]   // a rule allows it already
    [InlineData(true, false, true, false)]   // blocked: no question comes, only the refusal
    public void TheFirewallSentenceIsOnlyForAQuestionThatWillComeUp(bool enabled, bool allowed, bool blockRule, bool expectedSentence)
    {
        var facts = new SuperDropFirewallFacts(["private"], enabled, false, blockRule, allowed, null);
        var view = SuperDropWindowsFirewall.From(facts);
        Assert.Equal(expectedSentence, view.SentenceNeeded);
        Assert.Equal(blockRule && enabled, view.Blocked);
    }

    [Fact]
    public void BlockAllInboundIsABlockedStateAndAnUnreadFirewallStillGetsTheSentence()
    {
        Assert.True(SuperDropWindowsFirewall.From(new SuperDropFirewallFacts(["public"], true, true, null, null, null)).Blocked);
        Assert.True(SuperDropWindowsFirewall.From(new SuperDropFirewallFacts([], null, null, null, null, null)).SentenceNeeded);
    }

    private static string AppFolder([CallerFilePath] string here = "") => Path.GetFullPath(Path.Combine(Path.GetDirectoryName(here)!, "..", "SuperExplorer.App"));

    [Fact]
    public void AReleaseBuildHasNoRealCheckMode()
    {
        // the mode lives only between "#if SE_TEST_SEAMS" and "#endif": every line that mentions it is inside such a block
        var lines = File.ReadAllLines(Path.Combine(AppFolder(), "Program.cs"));
        var depth = 0;
        var mentions = 0;
        foreach (var line in lines)
        {
            var text = line.Trim();
            if (text.StartsWith("#if SE_TEST_SEAMS", StringComparison.Ordinal)) depth++;
            else if (text.StartsWith("#endif", StringComparison.Ordinal)) depth = Math.Max(0, depth - 1);
            else if (text.Contains("RealCheck", StringComparison.Ordinal) || text.Contains("real-check", StringComparison.Ordinal)) { mentions++; Assert.True(depth > 0, "outside the test seams: " + text); }
        }
        Assert.True(mentions >= 2);
    }
}
