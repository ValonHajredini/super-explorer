using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml.Data;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.IconView;

/// <summary>One tile. Its picture is there only while a container shows it, so a big folder holds no pictures but those.</summary>
public sealed partial class TileItem : INotifyPropertyChanged
{
    private ImageSource? picture;
    private double pictureLimit = double.PositiveInfinity;
    private string displayName, info;

    public TileItem(FileEntry entry)
    {
        Entry = entry;
        displayName = NameDisplay.Shown(entry);
        info = entry.IsDirectory ? "" : Formatting.SizeText(entry);
    }

    public FileEntry Entry { get; private set; }
    public string Name => Entry.Name;
    /// <summary>The name to write under the icon: without its extension when Settings say so.</summary>
    public string ShownName => NameDisplay.Shown(Entry);
    public double PictureOpacity => isCut || Entry.IsHidden ? 0.5 : 1;
    public double NameOpacity => isCut ? 0.5 : 1;
    private bool isCut;
    /// <summary>Cut and not pasted yet: drawn faded.</summary>
    public bool IsCut
    {
        get => isCut;
        set
        {
            if (isCut == value) return;
            isCut = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(PictureOpacity)));
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(NameOpacity)));
        }
    }

    public ImageSource? Picture { get => picture; set => Set(ref picture, value); }
    /// <summary>A small picture is not blown up beyond its own pixels.</summary>
    public double PictureLimit { get => pictureLimit; set => Set(ref pictureLimit, value); }
    /// <summary>The name as written under the icon: two lines at most, cut in the middle.</summary>
    public string DisplayName { get => displayName; set => Set(ref displayName, value); }
    /// <summary>"12 items" under a folder, the size under a file.</summary>
    public string Info { get => info; set => Set(ref info, value); }

    public bool HasThumbnail { get; set; }
    public (int Width, int Height) PicturePixels { get; set; }
    /// <summary>Cancelled when the tile's container is given to another.</summary>
    public CancellationTokenSource? Loading { get; set; }

    public event PropertyChangedEventHandler? PropertyChanged;

    /// <summary>The tile goes off the screen: stop what it asked for and let go of its picture.</summary>
    public void Release()
    {
        Loading?.Cancel();
        Loading = null;
        Picture = null;
        HasThumbnail = false;
        PicturePixels = default;
    }

    /// <summary>The same file, changed on disk.</summary>
    public void Update(FileEntry entry)
    {
        Entry = entry;
        if (!entry.IsDirectory) Info = Formatting.SizeText(entry);
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(PictureOpacity)));
    }

    private void Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return;
        field = value;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
    }
}

/// <summary>
/// The tiles, and which of them are selected, as ranges (<see cref="ISelectionInfo"/>): the stock bookkeeping is far too slow in
/// big folders, as the details view found.
/// </summary>
public sealed partial class TileList : ObservableCollection<TileItem>, ISelectionInfo
{
    public TileList() { }
    public TileList(IEnumerable<TileItem> tiles) : base(tiles) { }

    public IndexRanges Selected { get; private set; } = IndexRanges.Empty;

    /// <summary>The selection was changed through the grid: by the user, or by the view itself.</summary>
    public event Action? SelectionAsked;

    public void Preselect(IndexRanges tiles) => Selected = tiles;
    public void SelectRange(ItemIndexRange range) => Set(Selected.Union(Span(range)));
    public void DeselectRange(ItemIndexRange range) => Set(Selected.Except(Span(range)));
    public bool IsSelected(int index) => Selected.Contains(index);

    public IReadOnlyList<ItemIndexRange> GetSelectedRanges() =>
        Selected.Ranges.Select(r => new ItemIndexRange(r.First, (uint)r.Length)).ToList();

    private static IndexRanges Span(ItemIndexRange range) => IndexRanges.Span(range.FirstIndex, range.LastIndex);

    private void Set(IndexRanges tiles)
    {
        if (tiles.SameAs(Selected)) return;
        Selected = tiles;
        SelectionAsked?.Invoke();
    }

    protected override void InsertItem(int index, TileItem item)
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
