using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.ColumnView;

/// <summary>
/// The column view (w_38): View ▸ Columns (Ctrl+Shift+3) and a button next to the view switch. It previews the selection in its own
/// last column, so the preview pane stays away while it is the active pane's view.
/// </summary>
public sealed class ColumnViewFeature : Feature
{
    public const string Mode = "column";

    public override void Register(AppRegistry app)
    {
        app.Views.Add(new ViewContribution(Mode, 30, "Columns", context => new ColumnsView(context)) { HidesPreviewPane = true });
        app.Commands.Add(new Command("view.as-columns", 22, "Columns", context =>
        {
            if (context.Pane.ViewMode == Mode) return Task.CompletedTask;
            context.Window.Model.State.SetViewMode(context.PaneId, Mode);
            context.Window.Model.Announce(context.PaneId);
            return Task.CompletedTask;
        })
        {
            Keys = KeyChord.Parse("ctrl+shift+3"),
            Menu = new MenuPlacement("View", 0),
            Checked = context => context.Pane.ViewMode == Mode,
        });
        app.ToolbarItems.Add(new ToolbarItemContribution("view.columns", 11, ViewButton));
        app.TestStates.Add(new TestStateContribution("column-view", 10, ColumnsView.TestState));
    }

    private static FrameworkElement ViewButton(WindowContext window)
    {
        var button = new ToggleButton
        {
            Width = 36, Height = 32, Padding = new Thickness(0), IsTabStop = false,
            Content = new FontIcon { Glyph = "", FontSize = 14 },
        };
        AutomationProperties.SetAutomationId(button, "toolbar.view.as-columns");
        AutomationProperties.SetName(button, "Columns");
        ToolTipService.SetToolTip(button, "Columns (Ctrl+Shift+3)");
        void Show() => button.IsChecked = window.Model.ActivePane.ViewMode == Mode;
        button.Click += async (_, _) =>
        {
            await window.RunAsync("view.as-columns");
            Show(); // a click on the one already chosen un-checks it: check it again
            window.FocusActivePane?.Invoke();
        };
        window.Model.PaneChanged += _ => Show();
        window.Model.ActivePaneChanged += _ => Show();
        Show();
        return button;
    }
}
