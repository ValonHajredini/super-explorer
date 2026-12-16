using System.Runtime.CompilerServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.DetailsList;
using SuperExplorer.App.Features.FileOps;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Search;

/// <summary>
/// Ctrl+F: search this folder and below. The box at the right of the toolbar, Edit ▸ Find and its scopes, a status line, and the
/// state a test reads. The pane's own state (<see cref="PaneState.Search"/>) and the hits (<see cref="PaneEntries"/>) are Core's;
/// <see cref="SearchStore"/> runs the walk; the details list shows the results with a Folder column and the match in bold.
/// </summary>
public sealed class SearchFeature : Feature
{
    private static readonly ConditionalWeakTable<WindowContext, SearchStore> Stores = [];
    private static readonly ConditionalWeakTable<WindowContext, SearchBox> Boxes = [];
    private static readonly ConditionalWeakTable<WindowContext, SearchFilterBar> Bars = [];

    public static SearchStore For(WindowContext window) => Stores.GetValue(window, w => new SearchStore(w));

    public override void Register(AppRegistry app)
    {
        app.ToolbarItems.Add(new ToolbarItemContribution("search.box", 1000, window =>
        {
            var box = new SearchBox(window, For(window));
            Boxes.AddOrUpdate(window, box);
            return box.Element;
        }));

        app.Commands.Add(new Command("search.focus", 80, "Find", context =>
        {
            if (Boxes.TryGetValue(context.Window, out var box)) box.Focus();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+f"),
            KeysWorkInText = true,
            Menu = new MenuPlacement("Edit", 5),
        });
        app.Commands.Add(new Command("search.cancel", 81, "Close search", context =>
        {
            For(context.Window).Cancel(context.PaneId);
            context.Window.FocusActivePane?.Invoke();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("escape"),
            KeysNeedFileFocus = true,
            When = context => context.Pane.Search != null && InlineRename.Current == null,
        });

        var order = 82;
        foreach (var (key, scope) in new[] { ("subfolders", SearchScope.Subfolders), ("folder", SearchScope.Folder), ("pc", SearchScope.ThisPc) })
            app.Commands.Add(new Command("search.scope." + key, order++, SearchText.ScopeTitle(scope), context =>
            {
                For(context.Window).SetScope(context.PaneId, scope);
                return Task.CompletedTask;
            })
            {
                Menu = new MenuPlacement("Edit", 5, "Search in"),
                Checked = context => (context.Pane.Search?.Scope ?? For(context.Window).DefaultScope) == scope,
            });
        app.Commands.Add(new Command("search.skip-heavy", order, "Skip heavy folders", context =>
        {
            var on = !(context.Pane.Search?.SkipHeavy ?? For(context.Window).DefaultSkipHeavy);
            For(context.Window).SetSkipHeavy(context.PaneId, on);
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("Edit", 6, "Search in"),
            Checked = context => context.Pane.Search?.SkipHeavy ?? For(context.Window).DefaultSkipHeavy,
        });

        order = 90;
        // w_18: look inside files, and narrow the results by kind, date and size
        app.TopBars.Add(new TopBarContribution("search.bar", 20, window =>
        {
            var bar = new SearchFilterBar(window, For(window));
            Bars.AddOrUpdate(window, bar);
            return bar;
        }));
        foreach (var (key, match, title) in new[] { ("name", SearchMatch.Name, "Name"), ("contents", SearchMatch.NameAndContents, "Name and contents") })
            app.Commands.Add(new Command("search.match." + key, order++, title, context =>
            {
                For(context.Window).SetMatch(context.PaneId, match);
                return Task.CompletedTask;
            })
            {
                Menu = new MenuPlacement("Edit", 7, "Search by"),
                Checked = context => For(context.Window).MatchOf(context.PaneId) == match,
                Keys = match == SearchMatch.NameAndContents ? KeyChord.Parse("ctrl+shift+f") : null,
                KeysWorkInText = true,
            });
        app.Commands.Add(new Command("search.filter.add", order++, "Add search filter", context =>
        {
            For(context.Window).AddFilter(context.PaneId);
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("Edit", 8),
            When = context => SearchFilters.NextAttribute(For(context.Window).FiltersOf(context.PaneId)) != null,
        });
        app.Commands.Add(new Command("search.filters.clear", order++, "Clear search filters", context =>
        {
            For(context.Window).SetFilters(context.PaneId, []);
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("Edit", 8),
            When = context => For(context.Window).FiltersOf(context.PaneId).Count > 0,
        });
        // a test cannot pick from a pop-up list: it says the filters in words ("kind:image", "size:largerThan:1:megabytes")
        app.TestCommands.Add(new TestCommandContribution("search.test.filters", 70, (window, request) =>
        {
            var filters = request.TryGetProperty("filters", out var list)
                ? list.EnumerateArray().Select(f => SearchFilters.Parse(f.GetString() ?? "")).OfType<SearchFilter>().ToList() : [];
            For(window).SetFilters(window.Model.ActivePane.Id, filters);
            return Task.FromResult<object?>(new { filters = For(window).FiltersOf(window.Model.ActivePane.Id).Select(SearchFilters.Describe).ToList() });
        }));

        app.StatusItems.Add(new StatusItemContribution("status.search", 5, StatusRegion.Left, window =>
        {
            var store = For(window);
            var text = new TextBlock { Visibility = Visibility.Collapsed, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
            AutomationProperties.SetAutomationId(text, "status.search");
            void Show()
            {
                var line = store.Status(window.Model.ActivePane.Id);
                text.Text = line ?? "";
                text.Visibility = line == null ? Visibility.Collapsed : Visibility.Visible;
            }
            store.Changed += Show;
            window.WhenClosed(() => store.Changed -= Show);
            Show();
            return text;
        }));

        app.TestStates.Add(new TestStateContribution("search", 70, window =>
        {
            var id = window.Model.ActivePane.Id;
            return new
            {
                pane = For(window).Describe(id),
                boxText = Boxes.TryGetValue(window, out var box) ? box.Field.Text : null,
                boxFocused = box?.HasFocus() ?? false,
                bar = Bars.TryGetValue(window, out var bar) ? bar.Describe() : null,
                list = DetailsListView.Describe(id),
            };
        }));
    }
}
