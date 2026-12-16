using System.Runtime.CompilerServices;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Tabs;
using SuperExplorer.App.Model;

namespace SuperExplorer.App.Features.Transfers;

/// <summary>Progress and Cancel for copies and moves: the toolbar ring, its list, the taskbar, and a clean end when the app closes.</summary>
public sealed class TransfersFeature : Feature
{
    private static readonly ConditionalWeakTable<WindowContext, TransferButton> Buttons = [];
    private static readonly ConditionalWeakTable<TabWindow, object> Hooked = [];

    public override void Register(AppRegistry app)
    {
        app.ToolbarItems.Add(new ToolbarItemContribution("transfers.progress", 900, window =>
        {
            var center = TransferCenter.For(window.Services);
            center.Follow(window);
            if (window.Host is { } host && !Hooked.TryGetValue(host, out _))
            {
                Hooked.Add(host, host);
                // closing one window of several leaves the transfers be; closing the last one is closing the app
                host.Closed += (_, _) =>
                {
                    if (host.Manager.Windows.Count == 0) center.CancelAll();
                };
            }
            var button = new TransferButton(center, window);
            Buttons.AddOrUpdate(window, button);
            return button.Element;
        }));

        app.Commands.Add(new Command("transfers.show", 60, "Show transfers", context =>
        {
            if (Buttons.TryGetValue(context.Window, out var button)) button.Open();
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("View", 6),
            When = context => TransferCenter.For(context.Window.Services).Visible.Count > 0,
        });

        app.TestStates.Add(new TestStateContribution("transfers", 60, window =>
        {
            var center = TransferCenter.For(window.Services);
            return new
            {
                running = center.All.Select(t => new
                {
                    id = t.Id, kind = t.Kind.ToString(), title = t.Title, line = t.Line, current = t.Snapshot.CurrentName,
                    visible = t.IsVisible, visibleAfterMs = t.VisibleAfterMilliseconds, waiting = t.Snapshot.IsWaiting,
                    cancelling = t.IsCancelling, bytesDone = t.Snapshot.BytesDone, bytesTotal = t.Snapshot.BytesTotal,
                }).ToList(),
                shown = center.ShownCount,
                ring = Buttons.TryGetValue(window, out var button) ? button.State : null,
                taskbar = new { state = center.TaskbarState.ToString(), fraction = center.TaskbarFraction, result = center.TaskbarResult },
            };
        }));
    }
}
