using SuperExplorer.Core;
using Xunit;

namespace SuperExplorer.Core.Tests;

/// <summary>The Windows updater's rules (the Mac's X19 tests, ported).</summary>
public class UpdateRulesTests
{
    private static string Release(string tag = "v0.9.15", bool draft = false, bool pre = false, string asset = "SuperExplorer-0.9.15-setup.exe",
        string url = "https://github.com/x/y/releases/download/v0.9.15/SuperExplorer-0.9.15-setup.exe", string digest = "sha256:ABCDEF") =>
        "{\"tag_name\":\"" + tag + "\",\"draft\":" + draft.ToString().ToLower() + ",\"prerelease\":" + pre.ToString().ToLower()
        + ",\"html_url\":\"https://github.com/x/y/releases/tag/" + tag + "\",\"assets\":[{\"name\":\"notes.txt\",\"browser_download_url\":\"https://e/notes.txt\"},"
        + "{\"name\":\"" + asset + "\",\"browser_download_url\":\"" + url + "\",\"size\":1234,\"digest\":\"" + digest + "\"}]}";

    [Theory]
    [InlineData("0.9.15", "0.9.14", 1)]
    [InlineData("0.9.10", "0.9.9", 1)]
    [InlineData("v1.0", "0.9.99", 1)]
    [InlineData("0.9.15", "0.9.15", 0)]
    [InlineData("0.9.15-beta", "0.9.15", -1)]
    [InlineData("0.9", "0.9.0", 0)]
    public void VersionsCompare(string a, string b, int expected) =>
        Assert.Equal(expected, Math.Sign(AppVersion.Parse(a)!.Value.CompareTo(AppVersion.Parse(b)!.Value)));

    [Theory]
    [InlineData("")] [InlineData("abc")] [InlineData("1.x.2")] [InlineData("1.2.3.4.5")]
    public void NonVersionsAreRefused(string text) => Assert.Null(AppVersion.Parse(text));

    [Fact]
    public void TheInstallerIsPickedOutOfTheReleasesFiles()
    {
        var r = UpdateFeed.Parse(Release())!;
        Assert.Equal("0.9.15", r.Version);
        Assert.Equal("SuperExplorer-0.9.15-setup.exe", r.AssetName);
        Assert.Equal("abcdef", r.Sha256);
        Assert.Equal(1234, r.Size);
    }

    [Fact]
    public void DraftsPrereleasesAndReleasesWithoutTheInstallerAreNotOffered()
    {
        Assert.Null(UpdateFeed.Parse(Release(draft: true)));
        Assert.Null(UpdateFeed.Parse(Release(pre: true)));
        Assert.Null(UpdateFeed.Parse(Release(asset: "SuperExplorer-0.9.15.dmg")));
        Assert.Null(UpdateFeed.Parse(Release(tag: "nightly")));
        Assert.Null(UpdateFeed.Parse("not json"));
        Assert.Null(UpdateFeed.Parse("[]"));
    }

    [Fact]
    public void OnlyHttpsIsFollowedAndLoopbackHttpOnlyForTests()
    {
        var http = Release(url: "http://example.com/SuperExplorer-0.9.15-setup.exe");
        Assert.Null(UpdateFeed.Parse(http));
        var loop = Release(url: "http://127.0.0.1:5000/SuperExplorer-0.9.15-setup.exe");
        Assert.Null(UpdateFeed.Parse(loop));
        Assert.NotNull(UpdateFeed.Parse(loop, allowLocalHttp: true));
        Assert.Null(UpdateFeed.Parse(http, allowLocalHttp: true));
    }

    [Fact]
    public void OnlyANewerReleaseIsAnUpdate()
    {
        var r = UpdateFeed.Parse(Release())!;
        Assert.Equal(UpdateOutcome.Available, UpdateDecision.Decide("0.9.10", r));
        Assert.Equal(UpdateOutcome.UpToDate, UpdateDecision.Decide("0.9.15", r));
        Assert.Equal(UpdateOutcome.UpToDate, UpdateDecision.Decide("0.10.0", r));
        Assert.Equal(UpdateOutcome.Unreadable, UpdateDecision.Decide("0.9.10", null));
        Assert.Equal(UpdateOutcome.Unreadable, UpdateDecision.Decide("x", r));
    }

    [Fact]
    public void TheDigestMustMatchWhenOneIsListed()
    {
        Assert.True(UpdateDecision.DigestMatches(null, "00"));
        Assert.True(UpdateDecision.DigestMatches("abc", "ABC"));
        Assert.False(UpdateDecision.DigestMatches("abc", "abd"));
    }

    [Fact]
    public void TheButtonSaysWhatItDoes()
    {
        Assert.Equal("Update to 0.9.15", UpdateDecision.ButtonText("0.9.15", null));
        Assert.Equal("Updating… 42%", UpdateDecision.ButtonText("0.9.15", 42));
    }
}
