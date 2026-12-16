using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Input;
using SuperExplorer.App.Features.Tabs;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.E2E;

internal sealed partial class E2EDriver
{
    /// <summary>A light answer leaves out the names and a long selection (folders of thousands of entries).</summary>
    private const int LightSelectionLimit = 50;

    // what reached the window's content, so a test of click / key / type / drag can tell that real input arrived
    private string typed = "";
    private object? pressed;
    private object? released;
    private int dragMoves;
    private bool pointerDown;

    private void RecordInput(WindowContext context)
    {
        if (context.Root is not { } root) return;
        object At(PointerRoutedEventArgs args)
        {
            var point = args.GetCurrentPoint(root);
            return new { x = point.Position.X, y = point.Position.Y, right = point.Properties.IsRightButtonPressed };
        }
        root.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, args) =>
        {
            pressed = At(args);
            released = null;
            dragMoves = 0;
            pointerDown = true;
        }), handledEventsToo: true);
        root.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, args) =>
        {
            released = At(args);
            pointerDown = false;
        }), handledEventsToo: true);
        root.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler((_, _) =>
        {
            if (pointerDown) dragMoves++;
        }), handledEventsToo: true);
        root.AddHandler(UIElement.CharacterReceivedEvent, new Windows.Foundation.TypedEventHandler<UIElement, CharacterReceivedRoutedEventArgs>((_, args) =>
        {
            if (char.IsControl(args.Character)) return;
            typed += args.Character;
            if (typed.Length > 200) typed = typed[^200..];
        }), handledEventsToo: true);
    }

    private object State(bool light)
    {
        var testState = new Dictionary<string, object?>();
        if (windows.Count > 0)
            foreach (var contribution in registry.TestStates.Items) testState[contribution.Id] = contribution.Provide(windows[0].Context);
        return new
        {
            windows = windows.Select(w => WindowSnapshot(w.Window, light)).ToList(),
            features = testState,
            input = new { typed, pressed, released, dragMoves },
            app = new
            {
                pid = Environment.ProcessId,
                featureClasses = features,
                commands = registry.Commands.Items.Select(c => c.Id).ToList(),
                opened = services.Opened,
                userData = services.Environment.UserData,
                home = services.Environment.Home,
                recycleBin = services.TestRecycleBin,
                clipboardFile = services.Environment.ClipboardFile,
                clipboard = services.Clipboard.Read(),
                watched = services.Directories.WatchedCount,
            },
        };
    }

    private static object WindowSnapshot(TabWindow window, bool light)
    {
        var context = window.Context;
        var root = context.Root;
        var focused = root?.XamlRoot is { } xamlRoot ? FocusManager.GetFocusedElement(xamlRoot) as DependencyObject : null;
        return new
        {
            title = window.Title,
            theme = root?.ActualTheme == ElementTheme.Dark ? "dark" : "light",
            focused = focused == null ? null : AutomationProperties.GetAutomationId(focused),
            activeTab = window.SelectedIndex,
            tabs = window.Tabs.Select(t => (t.Context, State: t.Context.Model.State.ActiveTab)).Select(tab => new
            {
                activePane = tab.State.Panes.ToList().FindIndex(p => p.Id == tab.State.ActivePaneId),
                panes = tab.State.Panes.Select(p => PaneSnapshot(tab.Context, p, light)).ToList(),
            }).ToList(),
            frame = window.Frame,
            isMaximized = window.IsMaximized,
            handle = (long)window.Handle,
        };
    }

    private static object PaneSnapshot(WindowContext context, PaneState pane, bool light)
    {
        var entries = context.Model.Entries(pane.Id);
        return new
        {
            path = pane.Path,
            history = pane.History,
            historyIndex = pane.HistoryIndex,
            selection = light && pane.Selection.Count > LightSelectionLimit ? null : pane.Selection,
            selectionCount = pane.Selection.Count,
            viewMode = pane.ViewMode,
            sortKey = pane.Sort.Key.ToString().ToLowerInvariant(),
            sortAscending = pane.Sort.Ascending,
            showHidden = pane.ShowHidden,
            loadState = entries.State.ToString().ToLowerInvariant(),
            message = entries.Error?.Message,
            visibleNames = light ? null : entries.Entries.Select(e => e.Name).ToList(),
            visibleCount = entries.Entries.Count,
        };
    }
}
