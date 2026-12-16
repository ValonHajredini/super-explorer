using System.Runtime.CompilerServices;
using Microsoft.UI.Dispatching;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.StatusBar;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Groups;

/// <summary>
/// Groups of folders: show folders together as one tile above the list without moving anything on disk. File ▸ New group with
/// selection (Ctrl+Alt+G) or the right-click line makes one; its folders leave the list, a tile appears in the "Groups in…" strip,
/// and its flyout renames, recolours, adds and removes folders, shows it in the sidebar or ungroups it.
/// </summary>
public sealed class GroupsFeature : Feature
{
    private static readonly ConditionalWeakTable<WindowContext, Dictionary<PaneId, GroupsStrip>> Strips = [];

    public override void Register(AppRegistry app)
    {
        // the folders of a group are not listed in the folder it lives in
        app.Overlays.Add(new OverlayContribution("groups.host", 20, window =>
        {
            Host(window);
            return null;
        }));
        app.PaneTops.Add(new PaneTopContribution("groups.strip", 20, context =>
        {
            var strip = new GroupsStrip(context);
            Strips.GetOrCreateValue(context.Window)[context.PaneId] = strip;
            return strip.Element;
        }));

        app.Commands.Add(new Command("groups.new", 45, GroupText.NewGroupTitle(0), async context =>
        {
            var store = GroupsStore.For(context.Window.Services);
            var folders = Folders(context);
            if (folders.Count == 0) return;
            var made = store.Create(context.Path, folders.Select(f => f.Path).ToList());
            GroupsUi.RequestOpen(context.Window, made.Id, rename: true);
            context.Window.Model.Announce(context.PaneId); // the strip looks again
            await Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("File", 5),
            Keys = KeyChord.Parse("ctrl+alt+g"),
            KeysNeedFileFocus = true,
            When = context => context.Pane.Search == null && context.Window.Model.Entries(context.PaneId).State == LoadState.Loaded
                && Folders(context).Count > 0,
        });

        app.SidebarSections.Add(new SidebarSectionContribution("groups", 25, "Groups", ItemsAsync) { Watch = Watch });

        StatusBarSeams.GroupCount = window =>
        {
            var pane = window.Model.ActivePane;
            return pane.Search == null ? GroupsStore.For(window.Services).Book.GroupsIn(pane.Path).Count : 0;
        };

        app.TestStates.Add(new TestStateContribution("groups", 70, window =>
        {
            var store = GroupsStore.For(window.Services);
            var active = window.Model.ActivePane;
            return new
            {
                groups = store.Book.Groups.Select(g => new
                {
                    id = g.Id, name = g.Name, color = g.Color.ToString().ToLowerInvariant(), parent = g.Parent,
                    folders = g.Folders.Select(f => new { path = f.Path, id = f.Id }).ToList(), showInSidebar = g.ShowInSidebar,
                    away = store.IsAway(g.Id),
                }).ToList(),
                strip = Strips.TryGetValue(window, out var strips) && strips.TryGetValue(active.Id, out var strip) ? strip.Describe() : null,
                hiddenHere = store.Book.HiddenKeys(active.Path).Count,
                lookups = store.Lookups,
            };
        }));
        app.TestCommands.Add(new TestCommandContribution("groups.test.look-up", 10, async (window, _) =>
        {
            await GroupsStore.For(window.Services).RefreshAsync();
            return new { ok = true };
        }));
    }

    /// <summary>The selected folders (files are left out); empty with nothing selected.</summary>
    private static IReadOnlyList<FileEntry> Folders(CommandContext context) => context.Selection.Where(e => e.IsDirectory).ToList();

    private static void Host(WindowContext window)
    {
        var store = GroupsStore.For(window.Services);
        var model = window.Model;
        model.EntryFilter = pane =>
        {
            if (!GroupViews.HidesHeldFolders(pane.ViewMode)) return null;
            var hidden = store.Book.HiddenKeys(pane.Path);
            return hidden.Count == 0 ? null : rows => rows.Where(e => !(e.IsDirectory && hidden.Contains(GroupBook.Key(e.Path))));
        };
        var signature = store.Book.HidingSignature();
        void Changed()
        {
            var now = store.Book.HidingSignature();
            if (now != signature)
            {
                signature = now;
                _ = model.RefilterAsync();
            }
            model.Announce(model.ActivePane.Id); // the status bar's words
        }
        store.Changed += Changed;
        // folders renamed, moved or deleted by something else: looked for again every couple of seconds
        var timer = DispatcherQueue.GetForCurrentThread().CreateTimer();
        timer.Interval = TimeSpan.FromSeconds(2);
        timer.Tick += (_, _) => _ = store.RefreshAsync();
        timer.Start();
        window.WhenClosed(() =>
        {
            timer.Stop();
            store.Changed -= Changed;
        });
        if (signature.Length > 0) _ = model.RefilterAsync();
    }

    private static Task<IReadOnlyList<SidebarItem>> ItemsAsync(WindowContext window)
    {
        var store = GroupsStore.For(window.Services);
        IReadOnlyList<SidebarItem> items = store.Book.Groups.Where(g => g.ShowInSidebar).Select(group =>
        {
            var id = group.Id;
            var away = store.IsAway(id);
            return new SidebarItem("group:" + id, group.Name)
            {
                IsDimmed = away,
                ToolTip = away ? $"{group.Name} can’t be found: its folder is not reachable" : $"{group.Name} · {GroupText.FolderCount(group.Folders.Count)}",
                Activate = away ? () => Task.CompletedTask : () => OpenAsync(window, id),
                Menu =
                [
                    new SidebarAction("group-open", "Open group", () => OpenAsync(window, id)),
                    new SidebarAction("group-hide", "Hide from sidebar", () =>
                    {
                        store.SetShowInSidebar(id, false);
                        return Task.CompletedTask;
                    }),
                    new SidebarAction("group-ungroup", "Ungroup", () =>
                    {
                        store.Ungroup(id);
                        return Task.CompletedTask;
                    }),
                ],
            };
        }).ToList();
        return Task.FromResult(items);
    }

    private static void Watch(WindowContext window, Action reload)
    {
        var store = GroupsStore.For(window.Services);
        store.Changed += reload;
        window.WhenClosed(() => store.Changed -= reload);
    }

    /// <summary>Goes to the folder the group lives in and opens it there.</summary>
    private static async Task OpenAsync(WindowContext window, string id)
    {
        var store = GroupsStore.For(window.Services);
        if (store.Book.Group(id) is not { } group) return;
        var pane = window.Model.ActivePane;
        GroupsUi.RequestOpen(window, id);
        if (!PathUtil.Same(pane.Path, group.Parent) || pane.Search != null) await window.Model.NavigateAsync(pane.Id, group.Parent);
        else window.Model.Announce(pane.Id); // the strip is there: it opens the group
    }
}
