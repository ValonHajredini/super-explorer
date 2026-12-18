using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Updates;

/// <summary>
/// Updates (the Mac's X19): a green "Update to 0.9.15" button at the right of the status bar while a newer release is out (one click =
/// download, check, install, restart); Settings ▸ General ▸ Updates with "Check for Updates"; Help ▸ Check for Updates….
/// </summary>
public sealed class UpdatesFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.StatusItems.Add(new StatusItemContribution("updates.button", 1000, StatusRegion.Right, Button));

        app.Commands.Add(new Command("updates.check", 95, "Check for Updates…", context =>
            Updater.For(context.Window.Services).CheckAsync(manual: true))
        {
            Menu = new MenuPlacement("Help", 1),
        });
        app.Commands.Add(new Command("updates.install", 96, "Update Super Explorer", context =>
            Updater.For(context.Window.Services).InstallAsync())
        {
            When = context => Updater.For(context.Window.Services).UpdateAvailable,
        });

        app.SettingsSections.Add(new SettingsSectionContribution("updates", 90, "general", Section));

        app.TestStates.Add(new TestStateContribution("updates", 68, window =>
        {
            var u = Updater.For(window.Services);
            return new
            {
                state = u.State.ToString().ToLowerInvariant(),
                current = u.Current,
                available = u.Known?.Version,
                percent = u.Percent,
                failure = u.Failure,
                requests = u.Requests,
                launches = u.Launches,
                installer = u.LaunchedInstaller,
                lastChecked = u.LastChecked?.ToString("o"),
            };
        }));
    }

    private static FrameworkElement Button(WindowContext window)
    {
        var updater = Updater.For(window.Services);
        updater.StartSchedule();
        var button = new Microsoft.UI.Xaml.Controls.Button
        {
            Padding = new Thickness(10, 2, 10, 2), MinHeight = 0, Height = 22, CornerRadius = new CornerRadius(11),
            Background = new SolidColorBrush(Windows.UI.Color.FromArgb(255, 16, 124, 16)),
            Foreground = new SolidColorBrush(Microsoft.UI.Colors.White),
            BorderThickness = new Thickness(0), FontSize = 12, Visibility = Visibility.Collapsed,
            VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0),
        };
        AutomationProperties.SetAutomationId(button, "updates.button");
        button.Click += (_, _) => _ = updater.InstallAsync();

        void Refresh()
        {
            var show = updater.UpdateAvailable;
            button.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            if (updater.Known is not { } release) return;
            var busy = updater.State is UpdateState.Downloading or UpdateState.Starting;
            button.Content = UpdateDecision.ButtonText(release.Version, busy ? updater.Percent : null);
            button.IsEnabled = !busy;
            var label = busy ? "Updating Super Explorer" : $"Super Explorer {release.Version} is available — click to update";
            AutomationProperties.SetName(button, label);
            ToolTipService.SetToolTip(button, updater.State == UpdateState.Failed && updater.Failure != null ? updater.Failure : label);
        }
        updater.Changed += Refresh;
        window.WhenClosed(() => updater.Changed -= Refresh);
        Refresh();
        return button;
    }

    private static FrameworkElement Section(Settings.SettingsContext context)
    {
        var updater = Updater.For(context.Services);
        var panel = new StackPanel { Spacing = 8 };
        var header = new TextBlock { Text = "Updates", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
        var version = new TextBlock { Opacity = 0.8 };
        var status = new TextBlock { TextWrapping = TextWrapping.Wrap };
        var check = new Microsoft.UI.Xaml.Controls.Button { Content = "Check for Updates" };
        var install = new Microsoft.UI.Xaml.Controls.Button { Content = "Update Now", Visibility = Visibility.Collapsed };
        AutomationProperties.SetAutomationId(version, "updates.version");
        AutomationProperties.SetAutomationId(status, "updates.status");
        AutomationProperties.SetAutomationId(check, "updates.check");
        AutomationProperties.SetAutomationId(install, "updates.install");
        check.Click += (_, _) => _ = updater.CheckAsync(manual: true);
        install.Click += (_, _) => _ = updater.InstallAsync();

        void Refresh()
        {
            var info = AppInfo.VersionOf(System.Reflection.Assembly.GetEntryAssembly() ?? typeof(Updater).Assembly);
            version.Text = AppInfo.Name + " " + AppInfo.VersionLine(info.Version, info.Build)[8..];
            status.Text = updater.State switch
            {
                UpdateState.Checking => "Checking…",
                UpdateState.UpToDate => AppInfo.Name + " is up to date.",
                UpdateState.Available or UpdateState.Downloading or UpdateState.Starting when updater.Known is { } r =>
                    updater.State == UpdateState.Available ? $"{AppInfo.Name} {r.Version} is available." : UpdateDecision.ButtonText(r.Version, updater.Percent),
                UpdateState.Failed => updater.Failure ?? "",
                _ => updater.LastChecked is { } t ? $"Last checked: {t:g}" : "",
            };
            install.Visibility = updater.UpdateAvailable ? Visibility.Visible : Visibility.Collapsed;
            install.IsEnabled = updater.State is UpdateState.Available or UpdateState.Failed;
            check.IsEnabled = updater.State is not (UpdateState.Checking or UpdateState.Downloading or UpdateState.Starting);
        }
        updater.Changed += Refresh;
        context.Closed += () => updater.Changed -= Refresh;
        context.Shown += Refresh;
        Refresh();
        panel.Children.Add(header);
        panel.Children.Add(version);
        panel.Children.Add(status);
        panel.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { check, install } });
        return panel;
    }
}
