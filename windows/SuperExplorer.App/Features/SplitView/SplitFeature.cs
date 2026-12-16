using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using SuperExplorer.App.Chrome;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Terminal;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.SplitView;

/// <summary>
/// Split panes: View ▸ Split (one, two or four panes per tab; Ctrl+Alt+1…4), the toolbar's switch, closing a pane, going to the next /
/// previous pane (Tab and Shift+Tab with the keyboard in the files, Ctrl+Alt+Right / Left anywhere) and moving the dividers by key.
/// The panes are <c>Chrome/PaneGrid</c>; the rules are Core's <c>SplitLayout</c>.
/// </summary>
public sealed class SplitFeature : Feature
{
    private static readonly (string Id, TabLayout Layout, string Title, string Keys)[] Layouts =
    [
        ("split.single", TabLayout.Single, "Single pane", "ctrl+alt+1"),
        ("split.right", TabLayout.Right, "Split right", "ctrl+alt+2"),
        ("split.down", TabLayout.Down, "Split down", "ctrl+alt+3"),
        ("split.quad", TabLayout.Quad, "Four panes", "ctrl+alt+4"),
    ];

    public override void Register(AppRegistry app)
    {
        app.PaneTops.Add(new PaneTopContribution("split.header", 0, pane => new PaneHeader(pane)));

        var order = 0;
        foreach (var (id, layout, title, keys) in Layouts)
        {
            var wanted = layout;
            app.Commands.Add(new Command(id, 600 + order++, title, c => SetLayout(c.Window, wanted))
            {
                Keys = KeyChord.Parse(keys),
                KeysWorkInText = true,
                Menu = new MenuPlacement("View", 8, "Split"),
                Checked = c => c.Window.Model.Layout == wanted,
            });
        }
        app.Commands.Add(new Command("split.close-pane", 610, "Close pane", ClosePane)
        {
            Keys = KeyChord.Parse("ctrl+alt+w"),
            Menu = new MenuPlacement("View", 9, "Split"),
            When = Split,
        });
        app.Commands.Add(Walk("split.next-pane", 611, "Next pane", "ctrl+alt+right", next: true, needsFocus: false));
        app.Commands.Add(Walk("split.previous-pane", 612, "Previous pane", "ctrl+alt+left", next: false, needsFocus: false));
        // Tab / Shift+Tab: only with the keyboard in the files and nothing being typed (the router keeps text fields their Tab)
        app.Commands.Add(Walk("split.tab-next", 613, "Next pane (Tab)", "tab", next: true, needsFocus: true, menu: false));
        app.Commands.Add(Walk("split.tab-previous", 614, "Previous pane (Shift+Tab)", "shift+tab", next: false, needsFocus: true, menu: false));
        for (var n = 1; n <= 4; n++)
        {
            var number = n;
            app.Commands.Add(new Command("split.go-" + n, 620 + n, "Go to pane " + n, c => Go(c.Window, number - 1))
            {
                Menu = new MenuPlacement("View", 10, "Split"),
                When = c => c.Window.Model.ActiveTab.Panes.Count >= number && Split(c),
            });
        }
        app.Commands.Add(new Command("split.equalize", 630, "Equal sizes", c =>
        {
            PaneGrid.For(c.Window)?.Step(null, SplitRatio.Step.Smallest);
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("View", 11, "Split"),
            When = Split,
        });
        foreach (var (id, title, column, step) in new[]
        {
            ("split.divider-left", "Move the divider left", true, SplitRatio.Step.Less),
            ("split.divider-right", "Move the divider right", true, SplitRatio.Step.More),
            ("split.divider-up", "Move the divider up", false, SplitRatio.Step.Less),
            ("split.divider-down", "Move the divider down", false, SplitRatio.Step.More),
        })
        {
            var (isColumn, move) = (column, step);
            app.Commands.Add(new Command(id, 640, title, c =>
            {
                PaneGrid.For(c.Window)?.Step(isColumn, move);
                return Task.CompletedTask;
            })
            {
                Menu = new MenuPlacement("View", 12, "Split"),
                When = c => isColumn ? c.Window.Model.ActiveTab.Shape.HasColumnDivider : c.Window.Model.ActiveTab.Shape.HasRowDivider,
            });
        }

        app.ToolbarItems.Add(new ToolbarItemContribution("split.switch", 12, Switch));
        app.TestStates.Add(new TestStateContribution("split", 40, Describe));
    }

    private static bool Split(CommandContext c) => c.Window.Model.ActiveTab.Panes.Count > 1;

    private static async Task SetLayout(WindowContext window, TabLayout wanted)
    {
        var ending = TerminalCloseGuard.Busy(window, window.Model.ActiveTab.TerminalsEndedBy(wanted));
        if (!await TerminalCloseGuard.AllowAsync(window, ending) || window.IsClosed) return;
        await window.Model.SetLayoutAsync(wanted);
    }

    private static async Task ClosePane(CommandContext c)
    {
        var ending = TerminalCloseGuard.Busy(c.Window, [c.PaneId]);
        if (!await TerminalCloseGuard.AllowAsync(c.Window, ending) || c.Window.IsClosed) return;
        c.Window.Model.ClosePane(c.PaneId);
        c.Window.FocusActivePane?.Invoke();
    }

    private static Task Go(WindowContext window, int index)
    {
        var panes = window.Model.ActiveTab.Panes;
        if (index >= 0 && index < panes.Count)
        {
            window.Model.ActivatePane(panes[index].Id);
            window.FocusActivePane?.Invoke();
        }
        return Task.CompletedTask;
    }

    private static Command Walk(string id, int order, string title, string keys, bool next, bool needsFocus, bool menu = true) =>
        new(id, order, title, c =>
        {
            var model = c.Window.Model;
            var to = next ? model.ActiveTab.Shape.Next(model.ActiveTab.ActivePaneId) : model.ActiveTab.Shape.Previous(model.ActiveTab.ActivePaneId);
            if (to is { } pane)
            {
                model.ActivatePane(pane);
                c.Window.FocusActivePane?.Invoke();
            }
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse(keys),
            KeysNeedFileFocus = needsFocus,
            KeysWorkInText = !needsFocus,
            Menu = menu ? new MenuPlacement("View", 9, "Split") : null,
            When = Split,
        };

    // MARK: toolbar

    private static FrameworkElement Switch(WindowContext window)
    {
        var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        var buttons = new List<(ToggleButton Button, TabLayout Layout)>();
        void Show()
        {
            foreach (var (button, wanted) in buttons) button.IsChecked = window.Model.Layout == wanted;
        }
        foreach (var (id, layout, title, keys) in Layouts)
        {
            var button = new ToggleButton { Width = 36, Height = 32, Padding = new Thickness(0), IsTabStop = false };
            button.Content = Icon(layout, button);
            AutomationProperties.SetAutomationId(button, "toolbar." + id);
            AutomationProperties.SetName(button, title);
            ToolTipService.SetToolTip(button, $"{title} ({KeyChord.Parse(keys)})");
            var (command, wanted) = (id, layout);
            button.Click += async (_, _) =>
            {
                await window.RunAsync(command);
                Show(); // a click on the one already chosen un-checks it: check it again
                window.FocusActivePane?.Invoke();
            };
            buttons.Add((button, layout));
            bar.Children.Add(button);
        }
        window.Model.LayoutChanged += Show;
        Show();
        return bar;
    }

    /// <summary>A small picture of the layout: a frame with the dividers drawn in it, in the button's own colour.</summary>
    private static FrameworkElement Icon(TabLayout layout, Control owner)
    {
        var canvas = new Canvas { Width = 16, Height = 14 };
        var shapes = new List<Shape>();
        void Add(Shape shape)
        {
            shape.StrokeThickness = 1.2;
            shapes.Add(shape);
            canvas.Children.Add(shape);
        }
        Add(new Rectangle { Width = 15, Height = 13, Margin = new Thickness(0.5), RadiusX = 1.5, RadiusY = 1.5 });
        if (layout is TabLayout.Right or TabLayout.Quad) Add(new Line { X1 = 8, Y1 = 1, X2 = 8, Y2 = 13 });
        if (layout is TabLayout.Down or TabLayout.Quad) Add(new Line { X1 = 1, Y1 = 7, X2 = 15, Y2 = 7 });
        void Paint() { foreach (var shape in shapes) shape.Stroke = owner.Foreground; }
        owner.RegisterPropertyChangedCallback(Control.ForegroundProperty, (_, _) => Paint());
        owner.Loaded += (_, _) => Paint();
        Paint();
        return canvas;
    }

    // MARK: test state

    private static object Describe(WindowContext window)
    {
        var model = window.Model;
        var tab = model.ActiveTab;
        var grid = PaneGrid.For(window);
        var root = window.Root;
        object Frame(PaneId id)
        {
            if (grid?.Host(id)?.Element is not { } element || root == null || element.XamlRoot == null) return new { };
            var at = element.TransformToVisual(root).TransformPoint(new Windows.Foundation.Point(0, 0));
            return new { x = Math.Round(at.X), y = Math.Round(at.Y), width = Math.Round(element.ActualWidth), height = Math.Round(element.ActualHeight) };
        }
        return new
        {
            layout = tab.Layout.Name(),
            paneCount = tab.Panes.Count,
            active = tab.Panes.ToList().FindIndex(p => p.Id == tab.ActivePaneId) + 1,
            sizes = new { col = tab.Split.Col, row = tab.Split.Row },
            panes = tab.Panes.Select((p, i) => new
            {
                number = i + 1,
                id = p.Id.Raw,
                active = p.Id == tab.ActivePaneId,
                path = p.Path,
                marked = grid?.Host(p.Id)?.IsMarked ?? false,
                frame = Frame(p.Id),
            }).ToList(),
            dividers = new
            {
                column = grid?.Panel.ColumnDivider.Visibility == Visibility.Visible,
                row = grid?.Panel.RowDivider.Visibility == Visibility.Visible,
            },
            minimum = SplitMetrics.MinimumSize(tab.Shape, SplitPanel.Divider),
            windowMinimum = window.Host is { } host ? new { width = host.MinimumSize.Width, height = host.MinimumSize.Height } : null,
        };
    }
}
