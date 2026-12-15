using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Search;

/// <summary>
/// The strip under the address bar while a pane is searching: "Name | Name and contents", "Add filter" and one row per filter
/// (Kind, Date modified, Size), then the note of what a contents search left unread. Every control only asks the window's
/// <see cref="SearchStore"/> (which restarts the search at once); the same changes are commands (Edit menu). A narrow window clips
/// the rows (they scroll sideways) and never widens.
/// </summary>
public sealed class SearchFilterBar : StackPanel
{
    private static readonly SearchKind[] Kinds = Enum.GetValues<SearchKind>();
    private static readonly DateRangeKind[] Ranges = Enum.GetValues<DateRangeKind>();

    private readonly WindowContext window;
    private readonly SearchStore store;
    private readonly RadioButton byName = new() { Content = "Name", GroupName = "search-match" };
    private readonly RadioButton byContents = new() { Content = "Name and contents", GroupName = "search-match" };
    private readonly Button add = new() { Content = "Add filter" };
    private readonly StackPanel rows = new() { Spacing = 4 };
    private readonly TextBlock note = new() { Visibility = Visibility.Collapsed };
    private string built = "";
    private bool editing, refreshing;

    public SearchFilterBar(WindowContext window, SearchStore store)
    {
        this.window = window;
        this.store = store;
        Visibility = Visibility.Collapsed;
        Spacing = 4;
        Padding = new Thickness(12, 4, 12, 4);
        AutomationProperties.SetAutomationId(this, "search.bar");
        AutomationProperties.SetName(this, "Search options");

        byName.GroupName = byContents.GroupName = "search-match-" + Guid.NewGuid().ToString("N");
        Ident(byName, "search.match.name", "Search names only");
        Ident(byContents, "search.match.contents", "Search names and the text inside files");
        Ident(add, "search.filter.add", "Add filter");
        byName.Checked += (_, _) => Choose(SearchMatch.Name);
        byContents.Checked += (_, _) => Choose(SearchMatch.NameAndContents);
        add.Click += (_, _) => store.AddFilter(Id);

        var first = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        first.Children.Add(new TextBlock { Text = "Search by", VerticalAlignment = VerticalAlignment.Center });
        first.Children.Add(byName);
        first.Children.Add(byContents);
        first.Children.Add(add);
        Children.Add(Clipped(first));
        Children.Add(rows);
        AutomationProperties.SetAutomationId(note, "search.note");
        note.Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
        note.TextWrapping = TextWrapping.WrapWholeWords;
        Children.Add(note);

        store.Changed += Refresh;
        window.Model.PaneChanged += _ => Refresh();
        window.Model.ActivePaneChanged += _ => Refresh();
        window.WhenClosed(() => store.Changed -= Refresh);
        Refresh();
    }

    private PaneId Id => window.Model.ActivePane.Id;

    private static void Ident(DependencyObject element, string id, string name)
    {
        AutomationProperties.SetAutomationId(element, id);
        AutomationProperties.SetName(element, name);
    }

    /// <summary>A row that never asks for more width than it is given: it scrolls sideways instead.</summary>
    private static ScrollViewer Clipped(UIElement content) => new()
    {
        Content = content, HorizontalScrollMode = ScrollMode.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
        VerticalScrollMode = ScrollMode.Disabled, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, MinWidth = 0,
    };

    private void Choose(SearchMatch match)
    {
        if (!refreshing) store.SetMatch(Id, match);
    }

    private void Refresh()
    {
        if (editing) return;
        refreshing = true;
        try
        {
            var pane = window.Model.ActivePane;
            Visibility = pane.Search == null ? Visibility.Collapsed : Visibility.Visible;
            if (pane.Search == null) return;
            var match = store.MatchOf(pane.Id);
            byName.IsChecked = match == SearchMatch.Name;
            byContents.IsChecked = match == SearchMatch.NameAndContents;
            var filters = store.FiltersOf(pane.Id);
            add.IsEnabled = SearchFilters.NextAttribute(filters) != null;
            var key = string.Join('|', filters.Select(SearchFilters.Describe));
            if (key != built)
            {
                built = key;
                Rebuild(filters);
            }
            var text = store.Note(pane.Id);
            note.Text = text ?? "";
            note.Visibility = text == null ? Visibility.Collapsed : Visibility.Visible;
        }
        finally { refreshing = false; }
    }

    private void Rebuild(IReadOnlyList<SearchFilter> filters)
    {
        rows.Children.Clear();
        for (var i = 0; i < filters.Count; i++) rows.Children.Add(Clipped(Row(i, filters[i])));
    }

    private ComboBox Pick(string id, string name, IEnumerable<string> items, int selected, Action<int> chosen)
    {
        var box = new ComboBox { ItemsSource = items.ToList(), SelectedIndex = selected, MinWidth = 96 };
        Ident(box, id, name);
        box.SelectionChanged += (_, _) =>
        {
            if (!refreshing && box.SelectedIndex >= 0 && box.SelectedIndex != selected) chosen(box.SelectedIndex);
        };
        return box;
    }

    private StackPanel Row(int index, SearchFilter filter)
    {
        var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        AutomationProperties.SetAutomationId(line, "search.filter:" + filter.Attribute.ToString().ToLowerInvariant());
        AutomationProperties.SetName(line, SearchFilterLabels.AttributeTitle(filter.Attribute) + " filter");
        var attributes = Enum.GetValues<SearchFilterAttribute>();
        line.Children.Add(Pick("search.filter.attribute:" + index, "Filter by", attributes.Select(SearchFilterLabels.AttributeTitle),
            Array.IndexOf(attributes, filter.Attribute),
            at => store.SetFilters(Id, SearchFilters.Changing(store.FiltersOf(Id), index, attributes[at]))));

        switch (filter)
        {
            case SearchFilter.OfKind kind:
                line.Children.Add(Pick("search.filter.value:" + index, "Kind", Kinds.Select(SearchFilterLabels.KindTitle), Array.IndexOf(Kinds, kind.Kind),
                    at => store.ChangeFilter(Id, index, new SearchFilter.OfKind(Kinds[at]))));
                break;
            case SearchFilter.Modified modified:
                line.Children.Add(Pick("search.filter.value:" + index, "Date modified", Ranges.Select(SearchFilterLabels.DateTitle),
                    Array.IndexOf(Ranges, modified.Range.Kind), at => store.ChangeFilter(Id, index, new SearchFilter.Modified(
                        Ranges[at] == DateRangeKind.Custom ? SearchDateRange.Custom(DateTime.Today.AddDays(-7), DateTime.Today) : new SearchDateRange(Ranges[at])))));
                if (modified.Range.Kind == DateRangeKind.Custom)
                {
                    line.Children.Add(Date("search.filter.from:" + index, "From", modified.Range.From,
                        day => store.ChangeFilter(Id, index, new SearchFilter.Modified(SearchDateRange.Custom(day, modified.Range.To ?? day)))));
                    line.Children.Add(Date("search.filter.to:" + index, "To", modified.Range.To,
                        day => store.ChangeFilter(Id, index, new SearchFilter.Modified(SearchDateRange.Custom(modified.Range.From ?? day, day)))));
                }
                break;
            case SearchFilter.OfSize size:
                var comparisons = Enum.GetValues<SizeComparison>();
                var units = Enum.GetValues<SizeUnit>();
                line.Children.Add(Pick("search.filter.operator:" + index, "Size comparison", comparisons.Select(SearchFilterLabels.ComparisonTitle),
                    Array.IndexOf(comparisons, size.Comparison), at => store.ChangeFilter(Id, index, size with { Comparison = comparisons[at] })));
                var amount = new TextBox { Text = size.Amount.ToString("0.##", System.Globalization.CultureInfo.CurrentCulture), Width = 80 };
                Ident(amount, "search.filter.amount:" + index, "Size");
                amount.TextChanged += (_, _) =>
                {
                    if (refreshing || SearchFilters.ParseAmount(amount.Text) is not { } value) return;
                    editing = true; // the box keeps the keyboard: the rows are not rebuilt under it
                    try { store.ChangeFilter(Id, index, size with { Amount = value }); }
                    finally { editing = false; }
                    built = string.Join('|', store.FiltersOf(Id).Select(SearchFilters.Describe));
                };
                line.Children.Add(amount);
                line.Children.Add(Pick("search.filter.unit:" + index, "Size unit", units.Select(u => u.Symbol()), Array.IndexOf(units, size.Unit),
                    at => store.ChangeFilter(Id, index, size with { Unit = units[at] })));
                break;
        }

        var remove = new Button { Content = new FontIcon { Glyph = "", FontSize = 12 }, Padding = new Thickness(6) };
        Ident(remove, "search.filter.remove:" + index, $"Remove {SearchFilterLabels.AttributeTitle(filter.Attribute)} filter");
        ToolTipService.SetToolTip(remove, "Remove filter");
        remove.Click += (_, _) => store.RemoveFilter(Id, index);
        line.Children.Add(remove);
        return line;
    }

    private static CalendarDatePicker Date(string id, string name, DateTime? value, Action<DateTime> chosen)
    {
        var picker = new CalendarDatePicker { Date = value is { } day ? new DateTimeOffset(day) : null };
        Ident(picker, id, name);
        picker.DateChanged += (_, args) => { if (args.NewDate is { } date && args.NewDate != args.OldDate) chosen(date.Date); };
        return picker;
    }

    /// <summary>For the tests: what the strip shows.</summary>
    public object Describe() => new
    {
        shown = Visibility == Visibility.Visible,
        match = byContents.IsChecked == true ? "contents" : "name",
        addEnabled = add.IsEnabled,
        rows = rows.Children.Count,
        note = note.Visibility == Visibility.Visible ? note.Text : null,
    };
}
