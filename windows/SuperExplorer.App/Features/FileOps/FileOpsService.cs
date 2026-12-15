using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Features.Transfers;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core;
using SuperExplorer.Shell;

namespace SuperExplorer.App.Features.FileOps;

/// <summary>
/// Everything the user does to files, for one window: the clipboard, the call into <see cref="FileOperations"/>, the journal, what
/// gets selected afterwards and what the user is told. One entry point per operation; drag and drop uses
/// <see cref="TransferAsync"/>, a context menu runs the commands.
/// </summary>
public sealed class FileOpsService(WindowContext window)
{
    private long seen = long.MinValue;
    private ClipboardFiles? clipboard;
    private DispatcherTimer? poll;

    /// <summary>Operations under way (the driver's <c>state</c> says so, so a test can wait for quiet).</summary>
    public int Busy { get; private set; }

    /// <summary>How many tabs follow the clipboard now: a closed tab must not.</summary>
    public static int Following { get; private set; }

    private AppServices Services => window.Services;
    private IFileClipboard Clipboard => Services.Clipboard;

    private FileOperations Operations()
    {
        var owner = window.Root?.XamlRoot is { } root
            ? Microsoft.UI.Win32Interop.GetWindowFromWindowId(root.ContentIslandEnvironment.AppWindowId)
            : 0;
        return FileOperations.Create(Services.TestRecycleBin, Services.Environment.Home, owner);
    }

    // MARK: clipboard

    /// <summary>Follows the clipboard, whoever writes it, for the faded rows and the Paste line.</summary>
    public void Watch()
    {
        if (poll != null) return;
        poll = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(400) };
        poll.Tick += (_, _) => Look();
        poll.Start();
        Following++;
        window.WhenClosed(() =>
        {
            poll.Stop();
            Following--;
        });
        Look();
    }

    /// <summary>What the clipboard holds now (read again only when it changed).</summary>
    public ClipboardFiles? Look()
    {
        var sequence = Clipboard.Sequence;
        if (sequence == seen) return clipboard;
        var had = clipboard != null;
        clipboard = Clipboard.Read();
        seen = sequence;
        CutMarks.Show(clipboard);
        if (had != (clipboard != null)) window.Model.Announce(window.Model.ActivePane.Id); // the Paste line
        return clipboard;
    }

    public async Task CopyAsync(PaneId pane, bool cut)
    {
        var paths = window.Model.State.Pane(pane)?.Selection.ToList();
        if (paths is not { Count: > 0 }) return;
        try { Clipboard.Write(new ClipboardFiles(paths, cut)); }
        catch (IOException error)
        {
            await window.TellAsync(cut ? "The items couldn’t be cut." : "The items couldn’t be copied.", error.Message);
            return;
        }
        Look();
        window.Model.Announce(pane);
    }

    /// <param name="into">Another folder than the pane's (Paste on a folder's right-click menu).</param>
    public async Task PasteAsync(PaneId pane, string? into = null)
    {
        if ((into ?? window.Model.State.Pane(pane)?.Path) is not { } folder || Clipboard.Read() is not { } files) return;
        var sequence = Clipboard.Sequence;
        var outcome = await RunTransferAsync(pane, files.Paths, folder, files.Cut);
        var moved = Moved(outcome, files.Cut);
        var (write, rest) = ClipboardPlan.AfterPaste(files, moved, Clipboard.Sequence == sequence);
        if (write && outcome.Transferred.Cancelled)
        {
            // cancelled part-way: what was neither moved nor refused stays cut
            var left = TransferPlan.UnfinishedSources(files.Paths, moved, outcome.Transferred.Failures.Select(f => f.Path).ToList());
            rest = left.Count == 0 ? null : new ClipboardFiles(left, true);
        }
        if (!write) return;
        try
        {
            if (rest == null) Clipboard.Clear();
            else Clipboard.Write(rest);
        }
        catch (IOException error) { Services.Log.Write($"clipboard: {error.Message}"); }
        Look();
    }

    // MARK: operations

    /// <summary>
    /// Copies or moves into a folder, journals it, selects what arrived when <paramref name="pane"/> shows that folder, and tells
    /// of failures. Answers the sources that moved. Paste ends here, and drag and drop should.
    /// </summary>
    public async Task<IReadOnlyList<string>> TransferAsync(PaneId pane, IReadOnlyList<string> sources, string folder, bool move) =>
        Moved(await RunTransferAsync(pane, sources, folder, move), move);

    /// <summary>Shortcuts to <paramref name="sources"/> in a folder (a drop with Alt), journaled as new files and selected.</summary>
    public async Task LinkAsync(PaneId pane, IReadOnlyList<string> sources, string folder)
    {
        var made = new List<string>();
        var problems = new List<string>();
        Busy++;
        try
        {
            foreach (var source in sources)
            {
                var (path, problem) = await Task.Run(() => Shortcuts.Create(source, folder));
                if (path != null) made.Add(path);
                else if (problem != null) problems.Add(problem);
            }
        }
        finally { Busy--; }
        if (made.Count > 0) Record(JournalOp.NewFile, made.Select(p => new JournalItem(null, p)).ToList());
        await SelectAsync(pane, folder, made);
        if (problems.Count > 0) await window.TellAsync("A shortcut couldn’t be made.", string.Join("\n", problems.Distinct()));
    }

    private static IReadOnlyList<string> Moved(PasteOutcome outcome, bool move) =>
        move ? outcome.Transferred.Done.Select(i => i.From!).ToList() : [];

    private async Task<PasteOutcome> RunTransferAsync(PaneId pane, IReadOnlyList<string> sources, string folder, bool move)
    {
        var outcome = new PasteOutcome(new FileOpResult(), new FileOpResult());
        var center = TransferCenter.For(Services);
        var transfer = center.Begin(move ? TransferKind.Move : TransferKind.Copy, sources, folder);
        Busy++;
        try
        {
            await center.RunAsync(transfer, async tracker =>
            {
                using (Services.Directories.ReleaseWatches(move ? sources.ToList() : []))
                    outcome = await Operations().PasteAsync(sources, folder, move, tracker);
                // in the transfer's turn, so the journal keeps the order
                Record(move ? JournalOp.Move : JournalOp.Copy, outcome.Transferred.Done);
                Record(JournalOp.Duplicate, outcome.Duplicated.Done);
            });
        }
        finally { Busy--; }
        var arrived = outcome.Transferred.Done.Concat(outcome.Duplicated.Done)
            .Select(i => i.To).OfType<string>().Where(p => PathUtil.Same(PathUtil.Parent(p), folder)).ToList();
        await SelectAsync(pane, folder, arrived);
        await TellAsync(outcome.Transferred.Failures.Concat(outcome.Duplicated.Failures).ToList(),
            move ? FileOpAction.Move : FileOpAction.Copy);
        return outcome;
    }

    public async Task DuplicateAsync(PaneId pane)
    {
        if (window.Model.State.Pane(pane) is not { Selection.Count: > 0 } state) return;
        var folder = state.Path;
        var paths = state.Selection.ToList();
        var result = new FileOpResult();
        var center = TransferCenter.For(Services);
        var transfer = center.Begin(TransferKind.Duplicate, paths, folder);
        Busy++;
        try
        {
            await center.RunAsync(transfer, async tracker =>
            {
                result = await Operations().DuplicateAsync(paths, tracker);
                Record(JournalOp.Duplicate, result.Done);
            });
        }
        finally { Busy--; }
        await SelectAsync(pane, folder, result.Done.Select(i => i.To).OfType<string>().ToList());
        await TellAsync(result.Failures, FileOpAction.Duplicate);
    }

    public async Task RecycleAsync(PaneId pane)
    {
        if (window.Model.State.Pane(pane) is not { Selection.Count: > 0 } state) return;
        var paths = state.Selection.ToList();
        FileOpResult result;
        Busy++;
        try
        {
            using (Services.Directories.ReleaseWatches(paths))
                result = await Operations().RecycleAsync(paths);
        }
        finally { Busy--; }
        Record(JournalOp.Recycle, result.Done);
        await window.Model.ReloadAsync(pane);
        await TellAsync(result.Failures, FileOpAction.Recycle);
    }

    public async Task DeleteAsync(PaneId pane)
    {
        if (window.Model.State.Pane(pane) is not { Selection.Count: > 0 } state) return;
        var paths = state.Selection.ToList();
        var question = paths.Count == 1
            ? $"Permanently delete “{PathUtil.Name(paths[0])}”?"
            : $"Permanently delete these {paths.Count} items?";
        if (!await AskAsync(question, "It doesn’t go to the Recycle Bin. You can’t undo this.", "Delete", "Cancel")) return;
        FileOpResult result;
        Busy++;
        try
        {
            using (Services.Directories.ReleaseWatches(paths))
                result = await Operations().DeleteAsync(paths);
        }
        finally { Busy--; }
        Record(JournalOp.Delete, result.Done);
        await window.Model.ReloadAsync(pane);
        await TellAsync(result.Failures, FileOpAction.Delete);
    }

    /// <summary>A new folder or empty file in the pane's folder, selected and ready to be named.</summary>
    public async Task NewAsync(PaneId pane, NewFileKind? kind)
    {
        if (window.Model.State.Pane(pane)?.Path is not { } folder) return;
        var operations = Operations();
        var (path, failure) = kind is { } file ? await operations.NewFileAsync(folder, file) : await operations.NewFolderAsync(folder);
        if (path == null)
        {
            await TellAsync([failure!], FileOpAction.Create);
            return;
        }
        Record(kind == null ? JournalOp.NewFolder : JournalOp.NewFile, [new JournalItem(null, path)]);
        await SelectAsync(pane, folder, [path]);
        await BeginRenameAsync(window, pane, path);
    }

    // MARK: rename

    public async Task BeginRenameAsync(WindowContext context, PaneId pane, string path)
    {
        // the row may not be there yet (a new item, a big folder): look again for a moment
        for (var attempt = 0; attempt < 40; attempt++)
        {
            var entry = context.Model.Entries(pane).Entries.FirstOrDefault(e => PathUtil.Comparer.Equals(e.Path, path));
            if (entry != null && RenameViews.Of(context, pane) is { } view)
            {
                context.Model.SetSelection(pane, [entry.Path]);
                if (InlineRename.Begin(this, context, pane, view, entry)) return;
            }
            await Task.Delay(50);
        }
    }

    /// <summary>The text box's answer: asks what has to be asked, renames without ever replacing, journals, selects.</summary>
    public async Task RenameAsync(WindowContext context, PaneId pane, FileEntry entry, string typed, bool refocus)
    {
        if (string.Equals(typed, entry.Name, StringComparison.Ordinal)) return; // untouched, whatever the name is like
        // Windows drops these at the end anyway; a name that is only that stays as it was
        var name = typed.TrimEnd(' ', '.').TrimStart(' ');
        if (name.Length == 0 || string.Equals(name, entry.Name, StringComparison.Ordinal)) return;
        if (FileNaming.Problem(name) is { } problem)
        {
            await context.TellAsync($"“{entry.Name}” couldn’t be renamed.", FileNaming.Message(problem, name));
            return;
        }
        if (FileOpNames.ChangesExtension(entry.Name, name, entry.IsDirectory)
            && !await AskAsync("Change the file name extension?",
                "If you change a file name extension, the file might become unusable.", "Yes", "No")) return;

        var folder = PathUtil.Parent(entry.Path);
        var target = PathUtil.Combine(folder, name);
        string? refused;
        Busy++;
        try
        {
            using (Services.Directories.ReleaseWatches([entry.Path]))
                refused = await Task.Run(() => FileCalls.Rename(entry.Path, name));
        }
        finally { Busy--; }
        if (refused != null)
        {
            await context.TellAsync($"“{entry.Name}” couldn’t be renamed.", refused);
            return;
        }
        Record(JournalOp.Rename, [new JournalItem(entry.Path, target)]);
        // only if the user is still on it: Tab, or a click elsewhere, has its own selection
        var selection = context.Model.State.Pane(pane)?.Selection;
        if (selection is [var only] && PathUtil.Comparer.Equals(only, entry.Path))
        {
            await SelectAsync(pane, folder, [target]);
            if (refocus && InlineRename.Current == null) RenameViews.Of(context, pane)?.FocusItem(target);
        }
        else await context.Model.ReloadAsync(pane);
    }

    // MARK: after

    private void Record(JournalOp op, IReadOnlyList<JournalItem> items)
    {
        if (Services.Journal.Record(op, items) is { } entry)
            Services.Log.Write($"journal {entry.Id} {entry.Op} {string.Join(" | ", items.Select(i => $"{i.From} > {i.To}"))}");
    }

    private async Task SelectAsync(PaneId pane, string folder, IReadOnlyList<string> paths)
    {
        if (window.Model.State.Pane(pane) is not { } state || !PathUtil.Same(state.Path, folder)) return;
        await window.Model.ReloadAsync(pane);
        if (paths.Count > 0 && PathUtil.Same(state.Path, folder)) window.Model.SetSelection(pane, paths);
    }

    private async Task TellAsync(IReadOnlyList<FileOpFailure> failures, FileOpAction action)
    {
        if (failures.Count == 0) return;
        var (title, detail) = FileOpMessages.For(failures, action);
        await window.TellAsync(title, detail);
    }

    /// <summary>A yes / no question; the safe answer has the focus.</summary>
    private async Task<bool> AskAsync(string title, string message, string yes, string no)
    {
        Services.Log.Write($"asked: {title} {message}");
        if (window.Root?.XamlRoot is not { } xamlRoot) return false;
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root.ActualTheme, Title = title, Content = message,
            PrimaryButtonText = yes, CloseButtonText = no, DefaultButton = ContentDialogButton.Close,
        };
        AutomationProperties.SetAutomationId(dialog, "dialog");
        try { return await dialog.ShowAsync() == ContentDialogResult.Primary; }
        catch (System.Runtime.InteropServices.COMException) { return false; } // another dialog is up: the answer is no
    }
}
