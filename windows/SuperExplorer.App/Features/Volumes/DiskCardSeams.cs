using Microsoft.UI.Xaml;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Volumes;

/// <summary>A block a feature adds under the disk card's numbers (the selected folder's size, w_27).</summary>
internal interface IDiskCardFooter
{
    FrameworkElement Element { get; }
    /// <summary>The drive of the active pane changed, with its free and total bytes (null = the card is not shown).</summary>
    void VolumeChanged(VolumeInfo? volume, long free, long total);
    /// <summary>The footer draws its own usage bar: the card's plain one is hidden while this is true.</summary>
    bool ReplacesBar { get; }
    event Action? ReplacesBarChanged;
    object Describe();
}

internal static class DiskCardSeams
{
    /// <summary>Made once per window's card.</summary>
    public static List<Func<WindowContext, IDiskCardFooter>> Footers { get; } = [];
}
