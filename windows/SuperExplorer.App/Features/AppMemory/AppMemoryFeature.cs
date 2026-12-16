using System.Diagnostics;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Terminal;
using SuperExplorer.App.Model;

namespace SuperExplorer.App.Features.AppMemory;

/// <summary>
/// The bottom of the sidebar, under the disk card (the Mac's "Memory: 182 MB" row): how much memory the app holds, and at its right the
/// terminal button — "Open terminal here" in the folder of the active pane, as a split beside the files (Ctrl+` does the same).
/// </summary>
public sealed class AppMemoryFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.SidebarFooters.Add(new SidebarFooterContribution("sidebar.app-memory", 20, Create));
        app.TestStates.Add(new TestStateContribution("app-memory", 92, _ => new { megabytes = Megabytes() }));
    }

    /// <summary>The app's own memory (private bytes of this process), in whole MB. Web views and helpers are other processes.</summary>
    private static long Megabytes()
    {
        using var process = Process.GetCurrentProcess();
        return process.PrivateMemorySize64 / 1024 / 1024;
    }

    private static FrameworkElement Create(WindowContext window)
    {
        var memory = new TextBlock
        {
            VerticalAlignment = VerticalAlignment.Center,
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        AutomationProperties.SetAutomationId(memory, "sidebar.app-memory");
        var button = new Button
        {
            Content = new FontIcon { Glyph = "", FontSize = 14 }, // Segoe Fluent "CommandPrompt"
            Padding = new Thickness(8, 4, 8, 4), Background = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent),
            BorderThickness = new Thickness(0),
        };
        AutomationProperties.SetAutomationId(button, "sidebar.terminal");
        AutomationProperties.SetName(button, "Open terminal here");
        ToolTipService.SetToolTip(button, "Open terminal here");
        button.Click += (_, _) =>
        {
            var pane = window.Model.ActivePane;
            _ = TerminalFeature.Open(window, pane.Path, pane.Id, newPane: false);
        };
        var row = new Grid { Margin = new Thickness(16, 0, 8, 8) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(button, 1);
        row.Children.Add(memory);
        row.Children.Add(button);

        void Refresh() => memory.Text = $"Memory: {Megabytes():N0} MB";
        Refresh();
        var timer = DispatcherQueue.GetForCurrentThread().CreateTimer();
        timer.Interval = TimeSpan.FromSeconds(2);
        timer.Tick += (_, _) => Refresh();
        // it ticks only while the row can be seen
        row.Loaded += (_, _) => { Refresh(); timer.Start(); };
        row.Unloaded += (_, _) => timer.Stop();
        return row;
    }
}
