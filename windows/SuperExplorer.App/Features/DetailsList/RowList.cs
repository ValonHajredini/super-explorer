using System.Collections.ObjectModel;
using System.Collections.Specialized;
using Microsoft.UI.Xaml.Data;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>
/// The rows, and which of them are selected. The list asks its source to keep the selection (<see cref="ISelectionInfo"/>), which
/// is then a few ranges: the list's own bookkeeping takes seconds to select 100,000 rows and a minute and a half to let go of them.
/// Every change of the selection goes through the list (<c>SelectRange</c> / <c>DeselectRange</c>), so that the rows are redrawn.
/// </summary>
public sealed partial class RowList : ObservableCollection<RowItem>, ISelectionInfo
{
    public RowList() { }
    public RowList(IEnumerable<RowItem> rows) : base(rows) { }

    public IndexRanges Selected { get; private set; } = IndexRanges.Empty;

    /// <summary>The selection was changed through the list: by the user, or by the view itself.</summary>
    public event Action? SelectionAsked;

    /// <summary>The selection of a list that is not on screen yet.</summary>
    public void Preselect(IndexRanges rows) => Selected = rows;

    public void SelectRange(ItemIndexRange range) => Set(Selected.Union(Span(range)));

    public void DeselectRange(ItemIndexRange range) => Set(Selected.Except(Span(range)));

    public bool IsSelected(int index) => Selected.Contains(index);

    public IReadOnlyList<ItemIndexRange> GetSelectedRanges() =>
        Selected.Ranges.Select(r => new ItemIndexRange(r.First, (uint)r.Length)).ToList();

    private static IndexRanges Span(ItemIndexRange range) => IndexRanges.Span(range.FirstIndex, range.LastIndex);

    private void Set(IndexRanges rows)
    {
        if (rows.SameAs(Selected)) return;
        Selected = rows;
        SelectionAsked?.Invoke();
    }

    // a row that comes or goes moves the selected rows below it

    protected override void InsertItem(int index, RowItem item)
    {
        Selected = Selected.RowInserted(index);
        base.InsertItem(index, item);
    }

    protected override void RemoveItem(int index)
    {
        Selected = Selected.RowRemoved(index);
        base.RemoveItem(index);
    }
}
