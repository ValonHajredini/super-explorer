using System.Diagnostics;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.ContextMenu;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Preview;

/// <summary>
/// The preview pane (w_31, the Mac's P1): Alt+P shows a pane at the right edge that follows the active pane's selection. This feature
/// registers the pane itself, its commands and the baseline rows and buttons; the renderers (<c>PreviewImage</c> today, text, PDF,
/// HTML, sheets, media later) and every extra row, block and button are contributions of their own features.
/// </summary>
public sealed class PreviewFeature : Feature
{
    /// <summary>What the pane would have launched under e2e (nothing is ever started by a test).</summary>
    internal static readonly List<string> Revealed = [];
    internal static readonly List<string> OpenWithAsked = [];

    public override void Register(AppRegistry app)
    {
        app.Overlays.Add(new OverlayContribution("preview.host", 45, window =>
        {
            if (window.PreviewDock != null) _ = new PreviewPane(window);
            return null;
        }));

        app.Commands.Add(new Command("preview.toggle", 100, "Preview pane", context =>
        {
            var services = context.Window.Services;
            var settings = PreviewStore.Get(services);
            if (context.Window.Model.ActiveTab.HasTerminal)
            {
                context.Window.PreviewWithTerminal = !context.Window.PreviewWithTerminal;
                PreviewPane.For(context.Window)?.Refresh();
            }
            else PreviewStore.Set(services, settings with { Visible = !settings.Visible });
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("alt+p"),
            KeysWorkInText = false,
            Menu = new MenuPlacement("View", 7),
            Checked = context => PreviewStore.Get(context.Window.Services).Visible,
        });
        // the toolbar's last button, right of the search box: shows / hides the pane (the same command as Alt+P)
        app.ToolbarItems.Add(new ToolbarItemContribution("preview.toggle", 1100, window => ToggleButton(window)));
        AddZoom(app, "preview.zoom-in", 101, "Zoom in", "ctrl+=", z => z.ZoomIn());
        AddZoom(app, "preview.zoom-out", 102, "Zoom out", "ctrl+-", z => z.ZoomOut());
        AddZoom(app, "preview.zoom-fit", 103, "Zoom to fit", "ctrl+9", z => z.ZoomToFit());
        AddZoom(app, "preview.zoom-actual", 104, "Actual size", "ctrl+0", z => z.ActualSize());

        app.Commands.Add(new Command("preview.rotate", 105, "Rotate view", context =>
        {
            if (PreviewPane.For(context.Window) is { Renderer: IPreviewRotatable turn }) turn.Rotate();
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("View", 8),
            When = context => PreviewPane.For(context.Window) is { IsShown: true, Renderer: IPreviewRotatable },
        });

        // the rows every item has; other features add theirs (Size of a folder, Tags) and replace these by a higher priority
        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.created", 10, "Created", 0,
            entry => entry.Created is { } created ? new PreviewRowValue.Text(Formatting.FormatDate(created.ToLocalTime())) : null));
        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.modified", 20, "Modified", 0,
            entry => entry.Modified is { } modified ? new PreviewRowValue.Text(Formatting.FormatDate(modified.ToLocalTime())) : null));
        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.size-placeholder", 25, "Size", 0,
            entry => entry.IsDirectory ? new PreviewRowValue.Text("--") : null));
        app.PreviewInfoRows.Add(new PreviewInfoRowContribution("preview.row.where", 30, "Where", 0,
            entry => PathUtil.IsRoot(entry.Path) ? null : new PreviewRowValue.FolderLink(PathUtil.Parent(entry.Path), entry.Path)));

        // Open · Open with · More… (a 300-pixel pane holds three buttons)
        app.PreviewActions.Add(new PreviewActionContribution("preview.open", 10, PreviewActionPlacement.Button, "Open",
            context => context.Window.RunAsync("file.open", context.Pane))
        { When = context => context.Selection.Count > 0 });
        app.PreviewActions.Add(new PreviewActionContribution("preview.open-with", 20, PreviewActionPlacement.Button, "Open with",
            context => OpenWithAsync(context))
        { When = context => context.Selection is [{ IsDirectory: false }] });
        app.PreviewActions.Add(new PreviewActionContribution("preview.dropstack", 30, PreviewActionPlacement.More, "Add to Drop Stack",
            context => context.Window.RunAsync("dropstack.add", context.Pane))
        { When = context => context.Selection.Count > 0 && context.Window.Registry.Commands["dropstack.add"] != null });
        app.PreviewActions.Add(new PreviewActionContribution("preview.copy-path", 40, PreviewActionPlacement.More, "Copy as path",
            context => ContextMenus.CopyPathsAsync(context.Window, context.Paths))
        { When = context => context.Paths.Count > 0 });
        app.PreviewActions.Add(new PreviewActionContribution("preview.show-in-explorer", 50, PreviewActionPlacement.More, "Show in File Explorer",
            context => ShowInExplorerAsync(context))
        { When = context => context.Paths.Count > 0 });
        app.PreviewActions.Add(new PreviewActionContribution("preview.properties", 60, PreviewActionPlacement.More, "Properties",
            context => ContextMenus.PropertiesAsync(context.Window, context.Paths))
        { When = context => context.Paths.Count > 0 });

        app.TestStates.Add(new TestStateContribution("preview", 60, window =>
            PreviewPane.For(window)?.Describe() as object ?? new { shown = false }));
        app.TestStates.Add(new TestStateContribution("preview.recorded", 61, _ => new { revealed = Revealed.ToList(), openWith = OpenWithAsked.ToList() }));
        // a menu of buttons cannot be clicked by a test: this runs one of the pane's actions by id
        app.TestCommands.Add(new TestCommandContribution("preview.e2e-action", 60, async (window, request) =>
        {
            var id = request.GetProperty("id").GetString() ?? "";
            var pane = PreviewPane.For(window);
            if (pane != null) await pane.RunActionAsync(id);
            return new { ran = pane != null };
        }));
    }

    private static ToggleButton ToggleButton(WindowContext window)
    {
        var button = new ToggleButton
        {
            Width = 36, Height = 32, Padding = new Microsoft.UI.Xaml.Thickness(0), IsTabStop = false,
            Content = new FontIcon { Glyph = "\uE89F", FontSize = 16 },
        };
        AutomationProperties.SetAutomationId(button, "toolbar.preview");
        AutomationProperties.SetName(button, "Preview pane");
        void Sync()
        {
            var on = PreviewStore.Get(window.Services).Visible;
            button.IsChecked = on;
            ToolTipService.SetToolTip(button, on ? "Hide preview pane (Alt+P)" : "Show preview pane (Alt+P)");
        }
        // a click runs the command; the state follows the setting, so the keyboard and the menu keep the button right
        button.Click += (_, _) => { _ = window.RunAsync("preview.toggle"); Sync(); };
        PreviewStore.Changed += Sync;
        window.WhenClosed(() => PreviewStore.Changed -= Sync);
        Sync();
        return button;
    }

    private static void AddZoom(AppRegistry app, string id, int order, string title, string keys, Action<IPreviewZoomable> run) =>
        app.Commands.Add(new Command(id, order, title, context =>
        {
            if (PreviewPane.For(context.Window) is { Renderer: IPreviewZoomable zoom }) run(zoom);
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse(keys),
            Menu = new MenuPlacement("View", 8),
            When = context => PreviewPane.For(context.Window) is { IsShown: true, Renderer: IPreviewZoomable },
        });

    /// <summary>Windows' own "How do you want to open this file?" list. Under e2e it is only noted.</summary>
    private static Task OpenWithAsync(PreviewActionContext context)
    {
        var path = context.Selection[0].Path;
        OpenWithAsked.Add(path);
        context.Window.Services.Log.Write($"open-with {path}");
        if (context.Window.Services.Environment.IsE2E) return Task.CompletedTask;
        return Task.Run(() =>
        {
            var start = new ProcessStartInfo("rundll32.exe") { UseShellExecute = false };
            start.ArgumentList.Add("shell32.dll,OpenAs_RunDLL");
            start.ArgumentList.Add(path);
            try { Process.Start(start)?.Dispose(); }
            catch (System.ComponentModel.Win32Exception) { }
        });
    }

    /// <summary>The item selected in a File Explorer window (the folder itself when nothing is selected). Under e2e it is only noted.</summary>
    private static Task ShowInExplorerAsync(PreviewActionContext context)
    {
        var path = context.Paths[0];
        Revealed.Add(path);
        context.Window.Services.Log.Write($"reveal {path}");
        if (context.Window.Services.Environment.IsE2E) return Task.CompletedTask;
        var folderCard = context.Selection.Count == 0;
        return Task.Run(() =>
        {
            var start = new ProcessStartInfo("explorer.exe") { UseShellExecute = false };
            if (folderCard) start.ArgumentList.Add(path);
            else start.Arguments = $"/select,\"{path}\"";
            try { Process.Start(start)?.Dispose(); }
            catch (System.ComponentModel.Win32Exception) { }
        });
    }
}
