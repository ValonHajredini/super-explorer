using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.IconView;

/// <summary>
/// The icon view: View ▸ as Icons (Ctrl+Shift+2) and as Details (Ctrl+Shift+6), the view switch in the toolbar, the icon-size
/// slider in the status bar, and the view each folder was left in.
/// </summary>
public sealed class IconViewFeature : Feature
{
    private const string Icons = "icon", Details = "list";

    public override void Register(AppRegistry app)
    {
        app.Views.Add(new ViewContribution(Icons, 20, "Icons", context => new IconsView(context)));

        AddViewCommand(app, "view.as-icons", 20, "Icons", Icons, "ctrl+shift+2");
        AddViewCommand(app, "view.as-list", 21, "Details", Details, "ctrl+shift+6");
        app.Commands.Add(new Command("view.icons-bigger", 22, "Larger icons", context => Resize(context, +16))
        {
            Menu = new MenuPlacement("View", 1),
            When = c => c.Pane.ViewMode == Icons,
        });
        app.Commands.Add(new Command("view.icons-smaller", 23, "Smaller icons", context => Resize(context, -16))
        {
            Menu = new MenuPlacement("View", 1),
            When = c => c.Pane.ViewMode == Icons,
        });

        app.ToolbarItems.Add(new ToolbarItemContribution("view.switch", 10, window =>
        {
            FolderViews.Follow(window); // here because it runs once for each window, before its panes are built
            return ViewSwitch(window);
        }));
        app.StatusItems.Add(new StatusItemContribution("status.icon-size", 50, StatusRegion.Right, IconSizeSlider));
        app.TestStates.Add(new TestStateContribution("icon-view", 10, IconsView.TestState));
    }

    private static void AddViewCommand(AppRegistry app, string id, int order, string title, string mode, string keys) =>
        app.Commands.Add(new Command(id, order, title, context =>
        {
            if (context.Pane.ViewMode == mode) return Task.CompletedTask;
            context.Window.Model.State.SetViewMode(context.PaneId, mode);
            context.Window.Model.Announce(context.PaneId);
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse(keys),
            Menu = new MenuPlacement("View", 0),
            Checked = context => context.Pane.ViewMode == mode,
        });

    private static Task Resize(CommandContext context, double by)
    {
        IconViewState.SetIconSize(context.Window, IconViewState.IconSize(context.Window) + by);
        return Task.CompletedTask;
    }

    private static FrameworkElement ViewSwitch(WindowContext window)
    {
        var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        var buttons = new List<(ToggleButton Button, string Mode)>();
        void Show()
        {
            var mode = window.Model.ActivePane.ViewMode;
            foreach (var (button, wanted) in buttons) button.IsChecked = mode == wanted;
        }
        foreach (var (command, mode, glyph, name, tip) in new[]
        {
            ("view.as-list", Details, "", "Details", "Details (Ctrl+Shift+6)"),
            ("view.as-icons", Icons, "", "Icons", "Icons (Ctrl+Shift+2)"),
            ("view.as-gallery", "gallery", "\uE8B9", "Gallery", "Gallery (Ctrl+Shift+8)"),
        })
        {
            var button = new ToggleButton
            {
                Width = 36, Height = 32, Padding = new Thickness(0), IsTabStop = false,
                Content = new FontIcon { Glyph = glyph, FontSize = 14 },
            };
            AutomationProperties.SetAutomationId(button, "toolbar." + command);
            AutomationProperties.SetName(button, name);
            ToolTipService.SetToolTip(button, tip);
            button.Click += async (_, _) =>
            {
                await window.RunAsync(command);
                Show(); // a click on the one already chosen un-checks it: check it again
                window.FocusActivePane?.Invoke();
            };
            buttons.Add((button, mode));
            bar.Children.Add(button);
        }
        window.Model.PaneChanged += _ => Show();
        window.Model.ActivePaneChanged += _ => Show();
        Show();
        return bar;
    }

    private static FrameworkElement IconSizeSlider(WindowContext window)
    {
        var slider = new Slider
        {
            Minimum = IconGridMetrics.MinIconSize, Maximum = IconGridMetrics.MaxIconSize, StepFrequency = 1,
            Value = IconViewState.IconSize(window), Width = 120, Height = 32, Margin = new Thickness(0, -7, 0, -7),
        };
        AutomationProperties.SetAutomationId(slider, "status.icon-size");
        AutomationProperties.SetName(slider, "Icon size");
        slider.ValueChanged += (_, args) => IconViewState.SetIconSize(window, args.NewValue);
        // the event lives as long as the app: the slider listens only while it is in a window
        void Follow() => slider.Value = IconViewState.IconSize(window);
        slider.Loaded += (_, _) =>
        {
            IconViewState.IconSizeChanged -= Follow;
            IconViewState.IconSizeChanged += Follow;
            Follow();
        };
        slider.Unloaded += (_, _) => IconViewState.IconSizeChanged -= Follow;
        void Show() => slider.Visibility = window.Model.ActivePane.ViewMode == Icons ? Visibility.Visible : Visibility.Collapsed;
        window.Model.PaneChanged += _ => Show();
        window.Model.ActivePaneChanged += _ => Show();
        Show();
        return slider;
    }
}
