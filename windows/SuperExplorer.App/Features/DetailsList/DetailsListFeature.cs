using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.DetailsList;

/// <summary>The details view, View ▸ Sort by, View ▸ Columns and Edit ▸ Select all.</summary>
public sealed class DetailsListFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.Views.Add(new ViewContribution("list", 10, "Details", context => new DetailsListView(context)));

        var order = 30;
        foreach (var column in new[] { ListColumnId.Name, ListColumnId.Date, ListColumnId.Kind, ListColumnId.Size, ListColumnId.Created })
        {
            var key = column.SortKey();
            app.Commands.Add(new Command("list.sort." + column.Key(), order++, column.Title(),
                context => ListPreferences.SortByAsync(context.Window, context.PaneId, key))
            {
                Menu = new MenuPlacement("View", 2, "Sort by"),
                When = ShowsEntries,
                Checked = context => context.Pane.Sort.Key == key,
            });
        }
        foreach (var (id, title, ascending) in new[] { ("ascending", "Ascending", true), ("descending", "Descending", false) })
            app.Commands.Add(new Command("list.sort." + id, order++, title,
                context => ListPreferences.SortAsync(context.Window, context.PaneId, context.Pane.Sort with { Ascending = ascending }))
            {
                Menu = new MenuPlacement("View", 3, "Sort by"),
                When = ShowsEntries,
                Checked = context => context.Pane.Sort.Ascending == ascending,
            });

        order = 40;
        foreach (var column in ListColumns.HeaderMenu)
            app.Commands.Add(new Command("list.column." + column.Key(), order++, column.Title(), context =>
            {
                var layout = ListPreferences.Columns(context.Window, context.PaneId);
                ListPreferences.SetColumns(context.Window, context.PaneId, layout.WithVisible(!layout.IsVisible(column), column));
                return Task.CompletedTask;
            })
            {
                Menu = new MenuPlacement("View", 4, "Columns"),
                When = IsList,
                Checked = context => ListPreferences.Columns(context.Window, context.PaneId).IsVisible(column),
            });
        app.Commands.Add(new Command("list.columns.fit", order, "Size all columns to fit", context =>
        {
            ListPreferences.Fit(context.PaneId, null);
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("View", 5, "Columns"),
            When = IsList,
        });

        app.Commands.Add(new Command("edit.select-all", 10, "Select all", context =>
        {
            var rows = context.Window.Model.Entries(context.PaneId).Entries;
            var paths = new string[rows.Count];
            for (var i = 0; i < paths.Length; i++) paths[i] = rows[i].Path;
            context.Window.Model.SetListedSelection(context.PaneId, paths, paths.Length > 0 ? paths[0] : null);
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+a"),
            KeysNeedFileFocus = true,
            Menu = new MenuPlacement("Edit"),
            When = ShowsEntries,
        });
    }

    private static bool IsList(CommandContext context) => context.Pane.ViewMode == "list" && ShowsEntries(context);

    /// <summary>Sorting and Select all are for the details and the icon view alike (and Select all for the columns).</summary>
    private static bool ShowsEntries(CommandContext context) =>
        context.Pane.ViewMode is "list" or "icon" or "column" && context.Window.Model.Entries(context.PaneId).State == LoadState.Loaded;
}
