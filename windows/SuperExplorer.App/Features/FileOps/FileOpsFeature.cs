using System.Runtime.CompilerServices;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.FileOps;

/// <summary>Edit ▸ Cut / Copy / Paste and File ▸ New / Duplicate / Rename / Delete.</summary>
public sealed class FileOpsFeature : Feature
{
    private static readonly ConditionalWeakTable<WindowContext, FileOpsService> Services = [];

    /// <summary>The window's file operations: what drag and drop and a context menu call.</summary>
    public static FileOpsService For(WindowContext window) => Services.GetValue(window, w => new FileOpsService(w));

    public override void Register(AppRegistry app)
    {
        void Add(string id, int order, string title, string menu, int group, string? keys, bool fileFocus,
            Func<CommandContext, bool> when, Func<FileOpsService, CommandContext, Task> run) =>
            app.Commands.Add(new Command(id, order, title, context => run(For(context.Window), context))
            {
                Menu = new MenuPlacement(menu, group),
                Keys = keys == null ? null : KeyChord.Parse(keys),
                KeysNeedFileFocus = fileFocus,
                When = when,
            });

        static bool Listed(CommandContext c) => c.Window.Model.Entries(c.PaneId).State == LoadState.Loaded;
        static bool Selected(CommandContext c) => Listed(c) && c.Pane.Selection.Count > 0;

        Add("edit.cut", 1, "Cut", "Edit", -1, "ctrl+x", true, Selected, (s, c) => s.CopyAsync(c.PaneId, cut: true));
        Add("edit.copy", 2, "Copy", "Edit", -1, "ctrl+c", true, Selected, (s, c) => s.CopyAsync(c.PaneId, cut: false));
        Add("edit.paste", 3, "Paste", "Edit", -1, "ctrl+v", true,
            c => Listed(c) && For(c.Window).Look() != null, (s, c) => s.PasteAsync(c.PaneId));

        Add("file.new-folder", 20, "New folder", "File", 1, "ctrl+shift+n", false, Listed, (s, c) => s.NewAsync(c.PaneId, null));
        Add("file.new-text-file", 21, "New text file", "File", 1, null, false, Listed,
            (s, c) => s.NewAsync(c.PaneId, NewFileKind.Text));
        Add("file.new-markdown-file", 22, "New Markdown file", "File", 1, null, false, Listed,
            (s, c) => s.NewAsync(c.PaneId, NewFileKind.Markdown));
        Add("file.rename", 30, "Rename", "File", 2, "f2", true, Selected, (s, c) => c.Pane.Selection.Count > 1
            ? Features.BatchRename.BatchRenameDialog.RunAsync(c.Window, c.PaneId, c.Selection) // several items: the batch dialog (w_30)
            : s.BeginRenameAsync(c.Window, c.PaneId,
                c.Pane.Anchor is { } anchor && c.Pane.Selection.Contains(anchor, PathUtil.Comparer) ? anchor : c.Pane.Selection[0]));
        // no key: in Explorer Ctrl+D deletes
        Add("file.duplicate", 31, "Duplicate", "File", 2, null, false, Selected, (s, c) => s.DuplicateAsync(c.PaneId));
        Add("file.delete", 40, "Delete", "File", 3, "delete", true, Selected, (s, c) => s.RecycleAsync(c.PaneId));
        Add("file.delete-permanently", 41, "Delete permanently", "File", 3, "shift+delete", true, Selected,
            (s, c) => s.DeleteAsync(c.PaneId));

        // nothing to see: each window starts following the clipboard when it is built
        app.StatusItems.Add(new StatusItemContribution("fileops.watch", 900, StatusRegion.Right, window =>
        {
            For(window).Watch();
            return new Microsoft.UI.Xaml.Controls.Border { Visibility = Microsoft.UI.Xaml.Visibility.Collapsed };
        }));

        app.TestStates.Add(new TestStateContribution("fileops", 50, window =>
        {
            var service = For(window);
            var rename = InlineRename.Current;
            return new
            {
                busy = service.Busy,
                following = FileOpsService.Following,
                cut = CutMarks.Paths.ToList(),
                journal = window.Services.Journal.Entries.Select(e => new
                {
                    id = e.Id,
                    op = e.Op.ToString(),
                    items = e.Items.Select(i => new { from = i.From, to = i.To, targetExisted = i.TargetExisted }).ToList(),
                }).ToList(),
                rename = rename == null ? null : new
                {
                    path = rename.Entry.Path, text = rename.Text,
                    selectionStart = rename.SelectionStart, selectionLength = rename.SelectionLength,
                },
            };
        }));
    }
}
