using System.ComponentModel;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>One row's data. The list makes elements only for the rows on screen; the texts are worded when a row first asks.</summary>
public sealed partial class RowItem(FileEntry entry) : INotifyPropertyChanged
{
    private ImageSource? icon;

    public FileEntry Entry { get; private set; } = entry;
    public string Name => Entry.Name;
    public string Modified => Formatting.DateText(Entry);
    public string Created => Entry.Created is { } utc ? Formatting.FormatDate(utc.ToLocalTime()) : "";
    public string Kind => Entry.Kind;
    public string Size => Formatting.SizeText(Entry);
    /// <summary>Hidden items shown on request are drawn faded, as Explorer draws them.</summary>
    public double IconOpacity => Entry.IsHiddenFromList ? 0.5 : 1;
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

    /// <summary>The same file, changed on disk: the row redraws where it is.</summary>
    public void Update(FileEntry changed)
    {
        Entry = changed;
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(null)); // every binding
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    public override string ToString() => Name;
}
