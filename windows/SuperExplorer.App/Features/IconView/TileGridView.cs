using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;

namespace SuperExplorer.App.Features.IconView;

/// <summary>A stock GridView whose tiles can be opened by assistive technology (and a test), as a double-click opens them.</summary>
public sealed partial class TileGridView : GridView
{
    /// <summary>A tile was activated through UI Automation.</summary>
    public event Action<TileItem>? Activated;

    protected override DependencyObject GetContainerForItemOverride() => new Tile(this);

    protected override bool IsItemItsOwnContainerOverride(object item) => item is Tile;

    private sealed partial class Tile(TileGridView grid) : GridViewItem
    {
        protected override AutomationPeer OnCreateAutomationPeer() => new TilePeer(this, grid);
    }

    private sealed partial class TilePeer(Tile tile, TileGridView grid) : FrameworkElementAutomationPeer(tile), IInvokeProvider
    {
        protected override object GetPatternCore(PatternInterface patternInterface) =>
            patternInterface == PatternInterface.Invoke ? this : base.GetPatternCore(patternInterface);

        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.ListItem;

        public void Invoke()
        {
            // answer the caller first: opening can replace the grid, this tile with it
            if (grid.ItemFromContainer(tile) is TileItem item) grid.DispatcherQueue.TryEnqueue(() => grid.Activated?.Invoke(item));
        }
    }
}
