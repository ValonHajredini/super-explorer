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
            When = context => TransferCenter.For(context.Window.Services) is var center && (center.Visible.Count > 0 || center.Externals.Count > 0 || center.Questions.Count > 0),
        });

        app.TestCommands.Add(new TestCommandContribution("transfers.e2e-external", 60, (window, request) =>
            Task.FromResult<object?>(ExternalTestRows.Run(TransferCenter.For(window.Services), request))));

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
                external = center.Externals.Select(e => new
                {
                    id = e.Id, key = e.Key, title = e.State.Title, line = e.IsCancelling ? "Cancelling…" : e.State.Line, current = e.State.Current,
                    fraction = e.State.Fraction, waiting = e.State.Waiting, phase = e.Phase.ToString(), cancellable = e.CanCancel,
                    cancelling = e.IsCancelling, actions = e.State.Actions.Select(a => a.Label).ToList(),
                }).ToList(),
                questions = center.Questions.Select(q => q.Key).ToList(),
                pausesRun = center.PausesRun,
                ringFraction = center.RingFraction,
                log = ExternalTestRows.Log,
                shown = center.ShownCount,
                ring = Buttons.TryGetValue(window, out var button) ? button.State : null,
                taskbar = new { state = center.TaskbarState.ToString(), fraction = center.TaskbarFraction, result = center.TaskbarResult },
            };
        }));
    }
}

/// <summary>
/// The external rows and questions made from a test, so that the list, the ring and the callbacks can be driven without Super Drop.
/// Only reached through the driver's test commands.
/// </summary>
internal static class ExternalTestRows
{
    /// <summary>What the rows' buttons and Cancel did ("cancel:key", "action:key:Label", "pause").</summary>
    public static readonly List<string> Log = [];
    private static readonly Dictionary<string, ExternalTransfer> Rows = [];

    public static object? Run(TransferCenter center, System.Text.Json.JsonElement request)
    {
        string Text(string name, string fallback = "") =>
            request.TryGetProperty(name, out var value) && value.ValueKind == System.Text.Json.JsonValueKind.String ? value.GetString()! : fallback;
        var op = Text("op");
        var key = Text("key");
        ExternalState State()
        {
            var actions = request.TryGetProperty("actions", out var list)
                ? list.EnumerateArray().Select(a => a.GetString()!).Select(label =>
                    new ExternalAction(label, () => { Log.Add($"action:{key}:{label}"); if (label == "Remove") Rows.GetValueOrDefault(key)?.Dismiss(); })).ToList()
                : [];
            double? fraction = request.TryGetProperty("fraction", out var f) && f.ValueKind == System.Text.Json.JsonValueKind.Number ? f.GetDouble() : null;
            return new ExternalState(Text("title", key))
            {
                Line = Text("line"), Current = Text("current"), Fraction = fraction, Actions = actions,
                Waiting = request.TryGetProperty("waiting", out var w) && w.ValueKind == System.Text.Json.JsonValueKind.True,
            };
        }
        switch (op)
        {
            case "begin":
                var cancellable = !request.TryGetProperty("cancellable", out var c) || c.ValueKind != System.Text.Json.JsonValueKind.False;
                Rows[key] = center.BeginExternal(key, State(), cancellable ? () => Log.Add("cancel:" + key) : null);
                break;
            case "update": Rows.GetValueOrDefault(key)?.Update(State()); break;
            case "stay": Rows.GetValueOrDefault(key)?.Stay(State()); break;
            case "dismiss": Rows.GetValueOrDefault(key)?.Dismiss(); break;
            case "question":
                center.SetQuestion(key, () => new Microsoft.UI.Xaml.Controls.TextBlock { Text = Text("title", key), TextWrapping = Microsoft.UI.Xaml.TextWrapping.Wrap });
                break;
            case "question-remove": center.RemoveQuestion(key); break;
            case "pause-hook": center.AddPauseHook(() => Log.Add("pause")); break;
        }
        return new { ok = true };
    }
}
