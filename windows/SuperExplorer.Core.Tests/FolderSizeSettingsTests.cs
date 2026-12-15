using SuperExplorer.Core;

namespace SuperExplorer.Core.Tests;

public class FolderSizeSettingsTests
{
    [Fact]
    public void OffByDefaultAndRoundTrips()
    {
        Assert.False(new FolderSizeSettings().ShowInList);
        Assert.False(FolderSizeSettings.FromJson(null).ShowInList);
        Assert.True(FolderSizeSettings.FromJson(new FolderSizeSettings(true).ToJson()).ShowInList);
    }

    [Fact]
    public void ADamagedFileIsTheDefault() => Assert.False(FolderSizeSettings.FromJson("{ nope").ShowInList);
}
