using System.Collections.ObjectModel;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.ColumnView;

/// <summary>
/// One column: the folder it lists, the list that shows it and what it knows about its rows. The folder the pane is in lists what
/// the pane lists (so rename, new folder and the clipboard see the same rows); every other column follows its folder on its own.
/// </summary>
internal sealed class ColumnFolder
{
    public ColumnFolder(string folder, int depth, double width, DataTemplate template, Style itemStyle)
    {
        Folder = folder;
        Depth = depth;
        List = new ListView
        {
            SelectionMode = ListViewSelectionMode.Extended, IsItemClickEnabled = false, ItemTemplate = template, ItemContainerStyle = itemStyle,
            ItemsSource = Items, Padding = new Thickness(0, 4, 0, 4), IsTabStop = true,
            // a stock list scrolls into place in a thin step: a column should not
            ItemContainerTransitions = new Microsoft.UI.Xaml.Media.Animation.TransitionCollection(),
        };
        AutomationProperties.SetAutomationId(List, "columns.list:" + depth);
        AutomationProperties.SetName(List, PathUtil.Name(folder));
        Message = new TextBlock
        {
            Margin = new Thickness(16), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Top,
            TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, IsHitTestVisible = false, Visibility = Visibility.Collapsed,
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        AutomationProperties.SetAutomationId(Message, "columns.message:" + depth);
        Host = new Grid { Width = width };
        Host.Children.Add(List);
        Host.Children.Add(Message);
    }

    public string Folder { get; }
    public int Depth { get; }
    public Grid Host { get; }
    public ListView List { get; }
    public TextBlock Message { get; }
    public ObservableCollection<ColumnItem> Items { get; private set; } = [];
    public IReadOnlyList<FileEntry> Shown { get; private set; } = [];
    /// <summary>Where each shown path is.</summary>
    public Dictionary<string, int> Index { get; private set; } = new(PathUtil.Comparer);
    public DirectoryStore.Subscription? Own { get; set; }
    /// <summary>What the folder's own listing last gave, for showing it again in another sort.</summary>
    public IReadOnlyList<FileEntry>? Raw { get; set; }
    public (bool Hidden, SortSpec Sort)? DisplayedAs { get; set; }
    public bool FollowsPane { get; set; }
    public int Reloads { get; private set; }
    public int Ticket;
    /// <summary>The paths the model wants selected here.</summary>
    public IReadOnlyList<string> Wanted { get; set; } = [];
    public string? Failure { get; private set; }
    public bool Loaded { get; private set; }

    public ColumnItem? Find(string path) => Index.TryGetValue(path, out var at) && at < Items.Count ? Items[at] : null;

    public void StopOwn()
    {
        Own?.Dispose();
        Own = null;
    }

    public void Fail(string? sentence)
    {
        Failure = sentence;
        Refresh();
    }

    /// <summary>Shows these rows: only what changed is touched, so the selection and the scroll position stay.</summary>
    public void SetEntries(IReadOnlyList<FileEntry> next)
    {
        Failure = null;
        Loaded = true;
        if (ReferenceEquals(Shown, next)) { Refresh(); return; }
        var diff = Items.Count == 0 || next.Count == 0 ? null : ListDiff.Between(Shown, next);
        if (diff == null)
        {
            foreach (var item in Items) item.Release();
            Items = new ObservableCollection<ColumnItem>(next.Select(e => new ColumnItem(e)));
            List.ItemsSource = Items;
        }
        else
        {
            for (var i = diff.Removed.Count - 1; i >= 0; i--)
            {
                Items[diff.Removed[i]].Release();
                Items.RemoveAt(diff.Removed[i]);
            }
            foreach (var i in diff.Inserted) Items.Insert(i, new ColumnItem(next[i]));
            foreach (var i in diff.Changed) Items[i].Update(next[i]);
        }
        Shown = next;
        var index = new Dictionary<string, int>(next.Count, PathUtil.Comparer);
        for (var i = 0; i < next.Count; i++) index[next[i].Path] = i;
        Index = index;
        Reloads++;
        Refresh();
    }

    public void Refresh()
    {
        var empty = Loaded && Failure == null && Items.Count == 0;
        Message.Text = Failure ?? (empty ? "This folder is empty." : "");
        Message.Visibility = Message.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        AutomationProperties.SetAutomationId(Message, (Failure != null ? "columns.message:" : "columns.empty:") + Depth);
    }

    public void Dispose()
    {
        StopOwn();
        Ticket++;
        foreach (var item in Items) item.Release();
    }
}
