using System.Text.Json;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.FileOps;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Tags;

/// <summary>
/// Colour tags (w_40): File ▸ Tags and the right-click line add and remove tags on the selection, the editor adds named ones, coloured
/// dots stand beside a tagged file's name in the details list and the icon view, the details list has a Tags column, the sidebar lists the
/// tags in use, and a click on one shows "Files tagged X" in the pane. A tag lives in an NTFS stream on the file (see
/// <c>SuperExplorer.Shell.TagFiles</c>); a drive that cannot keep it says so in a sentence. Ctrl+Z takes a tag edit back.
/// </summary>
public sealed class TagsFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        // starts the list of "Files tagged X" for the window (it follows the pane by itself)
        app.Overlays.Add(new OverlayContribution("tags.host", 25, window =>
        {
            TagPanes.For(window);
            TagStore.For(window.Services);
            return null;
        }));
        app.PaneTops.Add(new PaneTopContribution("tags.banner", 15, context => new TagBanner(context).Element));

        static bool Selected(CommandContext c) => c.Window.Model.Entries(c.PaneId).State == LoadState.Loaded && c.Pane.Selection.Count > 0;
        static IReadOnlyList<string> Paths(CommandContext c) => c.Selection.Select(e => e.Path).ToList();
        static TagCoverage Coverage(CommandContext c, string name) =>
            TagCoverages.OfPartlyKnown(name, TagStore.For(c.Window.Services).LookNow(Paths(c)));

        var order = 100;
        foreach (var color in TagColors.Order)
        {
            var tag = new FileTag(color.Name(), color);
            app.Commands.Add(new Command("tags.toggle." + color.ToString().ToLowerInvariant(), order++, tag.Name, context =>
            {
                var op = Coverage(context, tag.Name).Adds() ? (TagEditOp)new TagEditOp.Add(tag) : new TagEditOp.Remove(tag.Name);
                return TagStore.For(context.Window.Services).ApplyAsync(context.Window, op, Paths(context));
            })
            {
                Menu = new MenuPlacement("File", 7, "Tags"),
                When = Selected,
                Checked = context => context.Pane.Selection.Count <= 2000 && Coverage(context, tag.Name) == TagCoverage.All,
            });
        }
        app.Commands.Add(new Command("tags.edit", order++, "Tags…", context => TagEditor.ShowAsync(context.Window, Paths(context)))
        {
            Menu = new MenuPlacement("File", 7, "Tags"),
            When = Selected,
        });
        app.Commands.Add(new Command("tags.clear", order++, "Remove all tags", context =>
            TagStore.For(context.Window.Services).ApplyAsync(context.Window, new TagEditOp.Clear(), Paths(context)))
        {
            Menu = new MenuPlacement("File", 7, "Tags"),
            When = Selected,
        });
        app.Commands.Add(new Command("tags.close", order++, "Close the list of tagged files", context =>
        {
            TagPanes.For(context.Window).Close(context.PaneId);
            context.Window.FocusActivePane?.Invoke();
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("escape"),
            KeysNeedFileFocus = true,
            When = context => context.Pane.TaggedFiles != null && InlineRename.Current == null,
        });

        app.ContextMenuItems.Add(new ContextMenuContribution("tags", 45, ContextMenuGroup.Extras, MenuTarget.Items)
        {
            Title = "Tags",
            When = context => Selected(context),
            Submenu = _ => [.. TagColors.Order.Select(c => "tags.toggle." + c.ToString().ToLowerInvariant()), "tags.edit", "tags.clear"],
        });

        app.SidebarSections.Add(new SidebarSectionContribution("tags", 40, "Tags", window => Task.FromResult(Rows(window)))
        {
            Watch = (window, reload) =>
            {
                var store = TagStore.For(window.Services);
                var panes = TagPanes.For(window);
                store.InUseChanged += reload;
                panes.Changed += reload;
                window.WhenClosed(() =>
                {
                    store.InUseChanged -= reload;
                    panes.Changed -= reload;
                });
            },
        });

        app.TestStates.Add(new TestStateContribution("tags", 80, State));
        app.TestCommands.Add(new TestCommandContribution("tags.test.refuse-drive", 10, (window, request) =>
        {
            // a stand-in for an exFAT or FAT drive: every path under the prefix behaves as if its drive keeps no streams
            var prefix = request.TryGetProperty("prefix", out var p) ? p.GetString() ?? "" : "";
            TagStore.For(window.Services).RefuseDrive(prefix);
            return Task.FromResult<object?>(new { ok = true, prefix });
        }));
        app.TestCommands.Add(new TestCommandContribution("tags.test.flush", 20, (window, _) =>
        {
            TagStore.For(window.Services).Flush();
            return Task.FromResult<object?>(new { ok = true });
        }));
        app.TestCommands.Add(new TestCommandContribution("tags.test.forget-all", 30, (window, _) =>
        {
            TagStore.For(window.Services).ForgetAll();
            return Task.FromResult<object?>(new { ok = true });
        }));
    }

    private static IReadOnlyList<SidebarItem> Rows(WindowContext window)
    {
        var store = TagStore.For(window.Services);
        var panes = TagPanes.For(window);
        var current = window.Model.ActivePane.TaggedFiles;
        return TagSidebar.Rows(store.Index.InUse(), store.Colors.ColorOf).Select(tag =>
        {
            var name = tag.Name;
            return new SidebarItem("tag:" + name, name)
            {
                ToolTip = $"Files tagged “{name}”",
                TintRgb = tag.Color == TagColor.None ? null : tag.Color.Rgb(),
                Hollow = tag.Color == TagColor.None,
                IsCurrent = current != null && TagNames.Same(current, name),
                Activate = () =>
                {
                    panes.Show(window.Model.ActivePane.Id, name);
                    return Task.CompletedTask;
                },
            };
        }).ToList();
    }

    private static object State(WindowContext window)
    {
        var store = TagStore.For(window.Services);
        var active = window.Model.ActivePane;
        return new
        {
            store = new
            {
                reads = store.Reads, batches = store.Batches, writes = store.Writes, rereads = store.Rereads,
                undoRestores = store.UndoRestores, generation = store.Generation, files = store.Index.FileCount,
                told = store.Told.ToList(), trace = store.Trace.ToList(),
                failures = store.Failures.Select(f => new
                {
                    path = f.Path, kind = f.Kind.ToString().ToLowerInvariant(), volume = f.Volume, fileSystem = f.FileSystem,
                }).ToList(),
            },
            sidebar = Rows(window).Select(r => new { name = r.Title, color = r.TintRgb is { } c ? $"#{c:X6}" : null, current = r.IsCurrent }).ToList(),
            inUse = store.Index.InUse().Select(t => new { name = t.Name, count = t.Count }).OrderBy(t => t.name).ToList(),
            pane = TagPanes.For(window).Describe(active.Id),
            editor = TagEditor.Current?.Describe() ?? new { open = false },
            index = new { kind = "stream", stream = TagCodec.StreamName },
        };
    }
}
