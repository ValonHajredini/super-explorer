using System.Text.Json;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.ApplicationModel.DataTransfer;

namespace SuperExplorer.App.Features.DragDrop;

/// <summary>
/// Drag and drop like Explorer: files drag out of the list and the icon grid and drop on a folder row or tile, a list's background,
/// a sidebar row or an address-bar crumb. The rules are Core's <see cref="DropRules"/>; a drop is a transfer. The tab strip's drop
/// is the tabs feature's (<see cref="TabDrop"/>).
/// </summary>
public sealed class DragDropFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.TestStates.Add(new TestStateContribution("dragdrop", 70, window =>
        {
            var service = DropService.For(window);
            return new
            {
                ownDrag = FileDrag.Own?.ToList(),
                started = FileDrag.Started,
                lastDrag = FileDragSource.Last,
                hovering = service.Hovering,
                springs = service.Springs,
                lit = service.Lit,
                log = service.Log.Select(r => new { target = r.Target, folder = r.Folder, outcome = r.Outcome, items = r.Items, keys = r.Keys }).ToList(),
            };
        }));

        // A real drag session is modal and a test has no second program to start one from, so this hands the target what the system
        // hands it: the files, the keys and what the source allows. Everything after that is the real code.
        app.TestCommands.Add(new TestCommandContribution("dragdrop.e2e-drop", 70, async (window, request) =>
        {
            var paths = request.GetProperty("paths").EnumerateArray().Select(p => p.GetString()!).ToList();
            var keys = new DropKeys(Has(request, "keys", "ctrl"), Has(request, "keys", "shift"), Has(request, "keys", "alt"));
            var offered = request.TryGetProperty("offered", out _)
                ? (Has(request, "offered", "copy") ? DropEffects.Copy : 0) | (Has(request, "offered", "move") ? DropEffects.Move : 0)
                    | (Has(request, "offered", "link") ? DropEffects.Link : 0)
                : DropEffects.All;
            var own = request.TryGetProperty("own", out var o) && o.ValueKind == JsonValueKind.True;
            var phase = request.TryGetProperty("phase", out var ph) ? ph.GetString() : "drop";
            var service = DropService.For(window);
            if (phase == "leave")
            {
                service.DragEnded();
                return new { phase };
            }
            var number = request.TryGetProperty("pane", out var pn) && pn.ValueKind == JsonValueKind.Number ? pn.GetInt32() : 0;
            var site = SiteOf(window, request.GetProperty("target").GetString()!, number);
            var decision = await service.DecideAsync(paths, site.Folder, offered, keys);
            var answer = decision is DropDecision.Accepted a
                ? FileDrag.Answer(a.Choice, Allowed(offered), own).ToString() : DataPackageOperation.None.ToString();
            if (phase == "hover")
                service.Hover(decision.IsAccepted && site.Open != null ? site.Folder : null, site.Open);
            else if (decision is DropDecision.Accepted accepted && answer != nameof(DataPackageOperation.None))
            {
                service.DragEnded();
                // not awaited: the driver answers when the drop is under way, as a real drop is (a long copy has its Cancel)
                _ = service.PerformAsync(site.Pane, site.Folder, accepted, site.Kind, keys).ContinueWith(
                    t => window.Services.Log.Write($"drop failed: {t.Exception?.GetBaseException().Message}"), TaskContinuationOptions.OnlyOnFaulted);
            }
            else if (decision is DropDecision.Refused refused)
                service.Refused(site.Kind, site.Folder, refused, keys, paths);
            return new
            {
                phase, folder = site.Folder, decision = decision.Describe(), answer,
                caption = decision is DropDecision.Accepted c ? FileDrag.Caption(c.Choice, PathUtil.Name(site.Folder)) : null,
                items = (decision as DropDecision.Accepted)?.Items,
            };
        }));
    }

    private static bool Has(JsonElement request, string list, string word) =>
        request.TryGetProperty(list, out var found) && found.EnumerateArray().Any(e => e.GetString() == word);

    private static DataPackageOperation Allowed(DropEffects effects) =>
        (effects.HasFlag(DropEffects.Copy) ? DataPackageOperation.Copy : 0)
        | (effects.HasFlag(DropEffects.Move) ? DataPackageOperation.Move : 0)
        | (effects.HasFlag(DropEffects.Link) ? DataPackageOperation.Link : 0);

    /// <summary>"background", "entry:&lt;path&gt;" (a folder row or tile; anything else is the background), "sidebar:&lt;path&gt;", "crumb:&lt;path&gt;".</summary>
    private static DropSite SiteOf(WindowContext window, string target, int number = 0)
    {
        // "pane" (1…4) names the pane the drop lands in; without it the active one
        var panes = window.Model.ActiveTab.Panes;
        var pane = number >= 1 && number <= panes.Count ? panes[number - 1] : window.Model.ActivePane;
        void Open(string folder) => _ = window.Model.NavigateAsync(pane.Id, folder);
        if (target.StartsWith("entry:", StringComparison.Ordinal))
        {
            var path = target["entry:".Length..];
            var entry = window.Model.Entries(pane.Id).Entries.FirstOrDefault(e => PathUtil.Comparer.Equals(e.Path, path));
            if (entry is { IsDirectory: true }) return new DropSite(pane.Id, entry.Path, target, null, () => Open(entry.Path));
            // the column view (w_38) lists several folders at once: any folder it shows is a drop target, a column's background included
            if (entry == null && pane.ViewMode == "column" && Directory.Exists(PathUtil.ForApi(path)))
                return new DropSite(pane.Id, PathUtil.Normalize(path), target, null, () => Open(path));
        }
        else if (target.StartsWith("sidebar:", StringComparison.Ordinal) || target.StartsWith("crumb:", StringComparison.Ordinal))
        {
            var path = target[(target.IndexOf(':') + 1)..];
            return new DropSite(pane.Id, path, target, null, () => Open(path));
        }
        return new DropSite(pane.Id, pane.Path, "background");
    }
}
