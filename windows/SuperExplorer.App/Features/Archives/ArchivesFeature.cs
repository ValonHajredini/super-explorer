using System.Text.Json;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Transfers;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Archives;

/// <summary>
/// File ▸ Compress, Extract here, Extract to… (and the same lines of the right-click menu). A ZIP lands next to the items under a
/// name that is free, an extraction always makes one new folder; both are transfers, with Cancel, and both end in the journal so
/// Ctrl+Z takes them back. The rules are Core's (<see cref="ZipCompressor"/>, <see cref="ZipExtractor"/>).
/// </summary>
public sealed class ArchivesFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        static bool Listed(CommandContext c) => c.Window.Model.Entries(c.PaneId).State == LoadState.Loaded;
        static bool Compressible(CommandContext c) => Listed(c) && c.Selection.Count > 0;
        static bool Archives(CommandContext c) =>
            Listed(c) && c.Selection.Count > 0 && c.Selection.All(e => !e.IsDirectory && ZipNames.IsArchive(e.Name));

        app.Commands.Add(new Command("file.compress", 35, "Compress", c => ArchiveRunner.CompressAsync(c.Window, c.PaneId, c.Selection.Select(e => e.Path).ToList()))
        {
            Menu = new MenuPlacement("File", 4),
            When = Compressible,
            MenuTitle = c => c.Selection.Count switch
            {
                0 => "Compress",
                1 => $"Compress “{c.Selection[0].Name}”",
                var n => $"Compress {n} items",
            },
        });
        app.Commands.Add(new Command("archive.extract-here", 36, "Extract here", c => ArchiveRunner.ExtractHereAsync(c.Window, c.PaneId, c.Selection.Select(e => e.Path).ToList()))
        {
            Menu = new MenuPlacement("File", 4),
            When = Archives,
            MenuHidden = c => !Archives(c),
        });
        app.Commands.Add(new Command("archive.extract-to", 37, "Extract to…", c => ArchiveRunner.ExtractToAsync(c.Window, c.PaneId, c.Selection.Select(e => e.Path).ToList()))
        {
            Menu = new MenuPlacement("File", 4),
            When = Archives,
            MenuHidden = c => !Archives(c),
        });

        const int extras = ContextMenuGroup.Extras;
        app.ContextMenuItems.Add(new ContextMenuContribution("compress", 20, extras, MenuTarget.Items) { Command = "file.compress", Title = "Compress" });
        app.ContextMenuItems.Add(new ContextMenuContribution("extract-here", 21, extras, MenuTarget.Items) { Command = "archive.extract-here" });
        app.ContextMenuItems.Add(new ContextMenuContribution("extract-to", 22, extras, MenuTarget.Items) { Command = "archive.extract-to" });

        app.TestStates.Add(new TestStateContribution("archives", 70, _ => new
        {
            jobs = ArchiveRunner.Jobs.ToList(),
            pickerAsked = ArchiveRunner.PickerAsked,
            pickerStart = ArchiveRunner.PickerStart,
            told = ArchiveRunner.Told.ToList(),
        }));
    }
}

/// <summary>What an archive job did, for the driver's state.</summary>
public sealed record ArchiveJob(string Kind, string Source, string? Result, bool Cancelled, string? Failure, int LinksSkipped);

/// <summary>Runs the jobs: the transfer, the journal, the selection afterwards, the sentence when it did not work.</summary>
internal static class ArchiveRunner
{
    public static readonly List<ArchiveJob> Jobs = [];
    public static readonly List<string> Told = [];
    public static int PickerAsked;
    public static string? PickerStart;

    public static async Task CompressAsync(WindowContext window, PaneId pane, IReadOnlyList<string> paths)
    {
        var sources = CompressPlan.Sources(paths);
        if (sources.Count == 0) return;
        var folder = PathUtil.Parent(sources[0]);
        var center = TransferCenter.For(window.Services);
        var transfer = center.Begin(TransferKind.Compress, sources, folder); // synchronous: transfers keep the order of the user's actions
        string? landed = null, failure = null;
        var cancelled = false;
        await center.RunAsync(transfer, async tracker =>
        {
            try
            {
                landed = await Task.Run(() => ZipCompressor.Compress(sources, tracker));
                // in the transfer's turn, so the journal keeps the order
                window.Services.Journal.Record(JournalOp.Compress, [new JournalItem(null, landed)]);
            }
            catch (OperationCanceledException) { cancelled = true; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { failure = Why(e, sources[0]); }
        });
        Jobs.Add(new ArchiveJob("compress", sources[0], landed, cancelled, failure, 0));
        await SelectAsync(window, pane, folder, landed);
        if (failure != null) await TellAsync(window, sources.Count == 1 ? $"“{PathUtil.Name(sources[0])}” couldn’t be compressed." : "The items couldn’t be compressed.", failure);
    }

    public static async Task ExtractHereAsync(WindowContext window, PaneId pane, IReadOnlyList<string> archives)
    {
        foreach (var archive in archives) await ExtractAsync(window, pane, archive, PathUtil.Parent(archive));
    }

    public static async Task ExtractToAsync(WindowContext window, PaneId pane, IReadOnlyList<string> archives)
    {
        PickerAsked++;
        PickerStart = PathUtil.Parent(archives[0]);
        if (await AskFolderAsync(window, PickerStart) is not { } destination) return;
        foreach (var archive in archives) await ExtractAsync(window, pane, archive, PathUtil.Normalize(destination));
    }

    private static async Task ExtractAsync(WindowContext window, PaneId pane, string archive, string destination)
    {
        var center = TransferCenter.For(window.Services);
        var transfer = center.Begin(TransferKind.Extract, [archive], destination);
        ExtractResult? made = null;
        string? failure = null;
        var cancelled = false;
        await center.RunAsync(transfer, async tracker =>
        {
            try
            {
                made = await Task.Run(() => ZipExtractor.Extract(archive, destination, tracker));
                window.Services.Journal.Record(JournalOp.Extract, [new JournalItem(archive, made.Folder)]);
            }
            catch (OperationCanceledException) { cancelled = true; }
            catch (ZipException e) { failure = ArchiveText.Sentence(e); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { failure = Why(e, archive); }
        });
        Jobs.Add(new ArchiveJob("extract", archive, made?.Folder, cancelled, failure, made?.LinksSkipped ?? 0));
        await SelectAsync(window, pane, destination, made?.Folder);
        if (failure != null) await TellAsync(window, $"“{PathUtil.Name(archive)}” couldn’t be extracted.", failure);
        else if (made is { LinksSkipped: > 0 })
            await TellAsync(window, $"“{PathUtil.Name(archive)}” was extracted.",
                made.LinksSkipped == 1 ? "A link in it was left out: Windows only makes links when Developer Mode is on."
                    : $"{made.LinksSkipped} links in it were left out: Windows only makes links when Developer Mode is on.");
    }

    private static string Why(Exception e, string path)
    {
        if (e is UnauthorizedAccessException) return "You don’t have permission to do that.";
        var failure = FileOpFailure.FromHResult(path, e.HResult);
        return failure.Reason == FailureReason.Other ? e.Message : failure.Sentence;
    }

    private static async Task TellAsync(WindowContext window, string title, string detail)
    {
        Told.Add(title + " " + detail);
        await window.TellAsync(title, detail);
    }

    /// <summary>What was made is selected in the pane that shows its folder (Explorer selects what it just made).</summary>
    private static async Task SelectAsync(WindowContext window, PaneId pane, string folder, string? made)
    {
        if (made == null || window.IsClosed || window.Model.State.Pane(pane) is not { } state || !PathUtil.Same(state.Path, folder)) return;
        await window.Model.ReloadAsync(pane);
        if (window.Model.State.Pane(pane) is { } now && PathUtil.Same(now.Path, folder)) window.Model.SetSelection(pane, [made]);
    }

    /// <summary>The system's folder picker; under e2e the file <c>e2e-extract-pick.json</c> (<c>{"path": …}</c>; none = cancelled).</summary>
    private static async Task<string?> AskFolderAsync(WindowContext window, string start)
    {
        if (window.Services.Environment.IsE2E)
        {
            var file = Path.Combine(window.Services.Environment.UserData, "e2e-extract-pick.json");
            try
            {
                if (!File.Exists(file)) return null;
                using var document = JsonDocument.Parse(await File.ReadAllTextAsync(file));
                return document.RootElement.TryGetProperty("path", out var p) ? p.GetString() : null;
            }
            catch (Exception e) when (e is IOException or JsonException) { return null; }
        }
        var picker = new Windows.Storage.Pickers.FolderPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.Desktop };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, window.Host?.Handle ?? 0);
        return (await picker.PickSingleFolderAsync())?.Path;
    }
}
