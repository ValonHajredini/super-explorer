using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Controls;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>
/// A stock ListView whose rows can be "activated" by assistive technology (and by a test) the way a double-click opens them:
/// a plain ListView row offers only selection.
/// </summary>
public sealed partial class FileList : ListView
{
    /// <summary>A row was activated through UI Automation.</summary>
    public event Action<RowItem>? Activated;

    protected override DependencyObject GetContainerForItemOverride() => new Row(this);

    protected override bool IsItemItsOwnContainerOverride(object item) => item is Row;

    private sealed partial class Row(FileList list) : ListViewItem
    {
        protected override AutomationPeer OnCreateAutomationPeer() => new RowPeer(this, list);
    }

    private sealed partial class RowPeer(Row row, FileList list) : FrameworkElementAutomationPeer(row), IInvokeProvider
    {
        protected override object GetPatternCore(PatternInterface patternInterface) =>
            patternInterface == PatternInterface.Invoke ? this : base.GetPatternCore(patternInterface);

        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.ListItem;

        public void Invoke()
        {
            // answer the caller first: opening can replace the list, this row with it
            if (list.ItemFromContainer(row) is RowItem item) list.DispatcherQueue.TryEnqueue(() => list.Activated?.Invoke(item));
        }
    }
}
