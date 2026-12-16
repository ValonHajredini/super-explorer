using System.ComponentModel;
using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.ColumnView;

/// <summary>One row of a column. Its icon is there only while a container shows it.</summary>
public sealed partial class ColumnItem : INotifyPropertyChanged
{
    private ImageSource? picture;
    private bool isCut;

    public ColumnItem(FileEntry entry) => Entry = entry;

    public FileEntry Entry { get; private set; }
    public string Name => NameDisplay.Shown(Entry);
    public double Fade => isCut || Entry.IsHidden ? 0.5 : 1;
    public Visibility ArrowVisibility => Entry.IsDirectory ? Visibility.Visible : Visibility.Collapsed;
    public ImageSource? Picture { get => picture; set { if (!ReferenceEquals(picture, value)) { picture = value; Raise(); } } }
    /// <summary>Cancelled when the row's container is given to another.</summary>
    public CancellationTokenSource? Loading { get; set; }

    public bool IsCut
    {
        get => isCut;
        set
        {
            if (isCut == value) return;
            isCut = value;
            Raise(nameof(Fade));
        }
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    public void Release()
    {
        Loading?.Cancel();
        Loading = null;
        Picture = null;
    }

    /// <summary>The same file, changed on disk (or renamed in place).</summary>
    public void Update(FileEntry entry)
    {
        Entry = entry;
        Raise(nameof(Name));
        Raise(nameof(Fade));
        Raise(nameof(ArrowVisibility));
    }

    public void Refresh() => Raise(nameof(Name));

    private void Raise([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
}
