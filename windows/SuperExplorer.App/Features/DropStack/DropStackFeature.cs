using System.Runtime.CompilerServices;
using System.Text.Json;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.DragDrop;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;

namespace SuperExplorer.App.Features.DropStack;

/// <summary>
/// The Drop Stack: a card at the top of the sidebar that collects files from many folders (references only) and then moves,
/// copies or drags them out together. Rules in Core (<see cref="DropStack"/>); the state and what a journal entry means for it in
/// <see cref="DropStackStore"/>; the card is <see cref="DropStackCard"/>.
/// </summary>
public sealed class DropStackFeature : Feature
{
    private static readonly ConditionalWeakTable<WindowContext, DropStackCard> Cards = [];

    public override void Register(AppRegistry app)
    {
        app.SidebarHeaders.Add(new SidebarHeaderContribution("dropstack.card", 1, window =>
        {
            var card = new DropStackCard(window);
            Cards.AddOrUpdate(window, card);
            return card.Element;
        }));

        app.Commands.Add(new Command("dropstack.add", 42, "Add to Drop Stack", async context =>
        {
            await Store(context).AddAsync(context.Selection.Select(e => e.Path));
        })
        {
            Menu = new MenuPlacement("File", 6),
            When = context => !Store(context).Hidden && context.Selection.Count > 0,
        });
        app.Commands.Add(new Command("dropstack.move-all", 43, "Move Drop Stack to…", context => Store(context).RunAsync(context.Window, DropStackMode.Move))
        {
            Menu = new MenuPlacement("File", 6), When = Usable,
        });
        app.Commands.Add(new Command("dropstack.copy-all", 44, "Copy Drop Stack to…", context => Store(context).RunAsync(context.Window, DropStackMode.Copy))
        {
            Menu = new MenuPlacement("File", 6), When = Usable,
        });
        app.Commands.Add(new Command("dropstack.clear", 45, "Clear Drop Stack", context => Store(context).ClearAsync())
        {
            Menu = new MenuPlacement("File", 6), When = context => !Store(context).Hidden && Store(context).Paths.Count > 0,
        });
        app.Commands.Add(new Command("dropstack.keep", 46, "Keep Drop Stack After Moving", context =>
        {
            Store(context).SetKeep(!Store(context).Keep);
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("File", 6), Checked = context => Store(context).Keep,
            When = context => !Store(context).Hidden && Store(context).Paths.Count > 0,
        });
        app.Commands.Add(new Command("dropstack.toggle-items", 47, "Show or hide the Drop Stack's items", context =>
        {
            Store(context).SetExpanded(!Store(context).Expanded);
            return Task.CompletedTask;
        })
        {
            When = context => !Store(context).Hidden && Store(context).Paths.Count > 0,
        });
        app.Commands.Add(new Command("view.toggle-drop-stack", 91, "Drop Stack", context =>
        {
            Store(context).SetHidden(!Store(context).Hidden);
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("View", 6), Checked = context => !Store(context).Hidden,
        });

        // right-click: next to New group and Set apps, in the app's own block
        app.ContextMenuItems.Add(new ContextMenuContribution("dropstack.add", 20, ContextMenuGroup.Extras, MenuTarget.Items)
        {
            Command = "dropstack.add",
        });

        app.TestStates.Add(new TestStateContribution("dropstack", 80, window =>
        {
            var store = DropStackStore.For(window.Services);
            var summary = store.Summary;
            return new
            {
                hidden = store.Hidden,
                count = store.Paths.Count,
                items = store.Paths.Select(p =>
                {
                    var state = store.StateOf(p);
                    return new
                    {
                        path = p, name = PathUtil.Name(p), source = store.SourceName(p), state = state.Status.ToString().ToLowerInvariant(),
                        vanishing = state.Vanishing, reason = state.Reason, isFolder = store.IsDirectory(p),
                    };
                }).ToList(),
                folders = summary.Folders, bytes = summary.Bytes, summary = summary.Text, note = summary.Note,
                keep = store.Keep, expanded = store.Expanded, busy = store.Busy,
                notice = store.Notice is { } n ? new { text = n.Text, problem = n.Problem } : null,
                saved = store.Saves, checks = store.Checks, leftOut = store.LeftOut, available = store.Available.Count,
                lastAsk = store.LastAsk, dragging = store.Dragging,
                card = Cards.TryGetValue(window, out var card) ? card.Describe() : null,
            };
        }));

        // What a test cannot do. A drop on the card: the real handler adds what the data carries; this hands it the paths.
        app.TestCommands.Add(new TestCommandContribution("dropstack.e2e-drop", 80, async (window, request) =>
        {
            var store = DropStackStore.For(window.Services);
            var paths = request.GetProperty("paths").EnumerateArray().Select(p => p.GetString()!).ToList();
            var added = await store.AddAsync(paths);
            return new { operation = nameof(DataPackageOperation.Copy), added };
        }));

        // A real drag session is modal: this stands in for the begin and the end of the stack's own drag (what the fan does) so a
        // drop that follows (dragdrop.e2e-drop) is judged as the stack's own.
        app.TestCommands.Add(new TestCommandContribution("dropstack.e2e-drag", 81, (window, request) =>
        {
            var store = DropStackStore.For(window.Services);
            var phase = request.GetProperty("phase").GetString();
            if (phase == "begin") store.DragBegan(Core.DropStackOutcome.Roots(store.Available));
            else store.DragEnded(request.TryGetProperty("moved", out var moved) && moved.ValueKind == JsonValueKind.True);
            return Task.FromResult<object?>(new { dragging = store.Dragging });
        }));
    }

    private static DropStackStore Store(CommandContext context) => DropStackStore.For(context.Window.Services);

    private static bool Usable(CommandContext context)
    {
        var store = Store(context);
        return !store.Hidden && !store.Busy && store.Available.Count > 0;
    }
}
