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

    public static SearchStore For(WindowContext window) => Stores.GetValue(window, w => new SearchStore(w));

    public override void Register(AppRegistry app)
    {
        app.ToolbarItems.Add(new ToolbarItemContribution("search.box", 5, window =>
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
                list = DetailsListView.Describe(id),
            };
        }));
    }
}
