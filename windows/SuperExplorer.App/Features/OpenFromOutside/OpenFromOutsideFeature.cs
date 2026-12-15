using System.Text.Json;
using SuperExplorer.App.Extensibility;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.OpenFromOutside;

/// <summary>The test seams of "open from outside": paths delivered as a second launch would, and what was handed over.</summary>
public sealed class OpenFromOutsideFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.TestStates.Add(new TestStateContribution("open-from-outside", 10, _ =>
        {
            var shared = OutsideRequests.Shared;
            return new
            {
                ready = shared.IsReady,
                held = shared.Held,
                batches = shared.Batches.Select(b => new
                {
                    arguments = b.Arguments,
                    targets = b.Targets.Select(t => new { folder = t.Folder, select = t.SelectItem }),
                }),
            };
        }));

        // what a second launch does, without starting a process: {"args": [...], "cwd": "..."}
        app.TestCommands.Add(new TestCommandContribution("open-from-outside.e2e-deliver", 10, async (_, request) =>
        {
            var args = request.TryGetProperty("args", out var list) && list.ValueKind == JsonValueKind.Array
                ? list.EnumerateArray().Select(a => a.GetString() ?? "").ToList()
                : [];
            var cwd = request.TryGetProperty("cwd", out var c) ? c.GetString() ?? "" : "";
            OutsideRequests.Shared.Receive(new HandOver(args, cwd));
            await OutsideRequests.Shared.Settled();
            return "delivered";
        }));
    }
}
