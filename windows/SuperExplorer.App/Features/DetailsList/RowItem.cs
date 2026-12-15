using System.ComponentModel;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>One row's data. The list makes elements only for the rows on screen; the texts are worded when a row first asks.</summary>
public sealed partial class RowItem(FileEntry entry) : INotifyPropertyChanged
{
    private ImageSource? icon;

    public FileEntry Entry { get; private set; } = entry;
    /// <summary>The name as written in the list: without its extension when Settings say so (search results always show it whole).</summary>
    public string Name => SearchRoot == null ? NameDisplay.Shown(Entry) : Entry.Name;
    /// <summary>The way names are written changed.</summary>
    public void RefreshName() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Name)));
    public string Modified => Formatting.DateText(Entry);
    public string Created => Entry.Created is { } utc ? Formatting.FormatDate(utc.ToLocalTime()) : "";
    public string Kind => Entry.Kind;
    /// <summary>A folder shows what <see cref="ListSizeSeam"/> says (folder sizes, w_27) — "Calculating…", then the size — a file its own size.</summary>
    public string Size => SearchRoot == null && Entry.IsDirectory && ListSizeSeam.FolderCell?.Invoke(Entry) is { } folder ? folder : Formatting.SizeText(Entry);
    /// <summary>The folder size seam has a new answer.</summary>
    public void RefreshSize() => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Size)));
    /// <summary>The folder being searched, while this row is a search result (then <see cref="Where"/> says where the hit lives).</summary>
    public string? SearchRoot { get; init; }
    public SearchScope SearchScope { get; init; }
    /// <summary>A search result's Folder column.</summary>
    public string Where => SearchRoot == null ? "" : SearchText.FolderOf(SearchRoot, Entry.Path, SearchScope);
    /// <summary>Where the text was found, for a result a contents search found by it (the Found text column).</summary>
    public ContentMatch? Note { get; init; }
    public string Snippet => Note?.Snippet ?? "";
    public string SnippetTip => Note == null ? "" : SearchFilterLabels.MatchSummary(Note.Count, Note.Line);
    /// <summary>Hidden items shown on request are drawn faded, as Explorer draws them.</summary>
    public double IconOpacity => isCut || Entry.IsHiddenFromList ? 0.5 : 1;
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
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(IconOpacity)));
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(NameOpacity)));
        }
    }
    public bool IconRequested { get; set; }

    public ImageSource? Icon
    {
        get => icon;
        set
        {
            if (icon == value) return;
            icon = value;
            PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Icon)));
        }
    }

    /// <summary>
    /// The same name, changed on disk: the row redraws where it is. True when its icon has to be asked for again (a file became a
    /// folder or a link, or the other way round).
    /// </summary>
    public bool Update(FileEntry changed)
    {
        var another = Entry.IsDirectory != changed.IsDirectory || Entry.IsLink != changed.IsLink;
        Entry = changed;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null)); // every binding
        return another && IconRequested;
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    public override string ToString() => Name;
}
