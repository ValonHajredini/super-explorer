using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Settings;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// The near lane of Super Drop (w_57, w_58, w_60): arrange the map by Bluetooth distance, share a Wi-Fi with a trusted computer next to this one, and
/// pass small messages on. Everything here is off until the person turns Bluetooth on; see "Super Drop near" in windows\README.md.
/// </summary>
public sealed class SuperDropNearFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        // a launch brings the radio back, but only when the switch was on (the centre makes nothing before)
        app.Overlays.Add(new OverlayContribution("superdrop.near", 93, window =>
        {
            SuperDropService.For(window.Services).StartIfUsed();
            SuperDropNear.Start(window.Services);
            return null;
        }));

        app.Commands.Add(new Command("superdrop.bluetooth", 650, "Use Bluetooth to arrange the map", c =>
        {
            var center = SuperDropBluetoothCenter.For(c.Window.Services);
            center.SetEnabled(!center.Enabled);
            return Task.CompletedTask;
        })
        {
            Checked = c => SuperDropBluetoothCenter.For(c.Window.Services).Enabled,
            Menu = new MenuPlacement("View", 15, "Super Drop"), MenuHidden = c => !SuperDropService.For(c.Window.Services).IsInUse,
        });
        app.Commands.Add(new Command("superdrop.arrange-by-distance", 651, "Arrange by distance", c =>
        {
            var center = SuperDropBluetoothCenter.For(c.Window.Services);
            center.SetArrangeByDistance(!center.ArrangeByDistance);
            return Task.CompletedTask;
        })
        {
            When = c => SuperDropBluetoothCenter.For(c.Window.Services).Enabled,
            Checked = c => SuperDropBluetoothCenter.For(c.Window.Services).ArrangeByDistance,
            Menu = new MenuPlacement("View", 15, "Super Drop"), MenuHidden = c => !c.Pane.IsSuperDrop,
        });

        app.SettingsSections.Add(new SettingsSectionContribution("superdrop.bluetooth", 35, "superdrop", c => Live(c, () => Bluetooth(c))));
        SuperDropSeams.StateExtras.Add(new SuperDropStateContribution("superdrop.near", 91, window => SuperDropNear.State(window.Services)));

        SuperDropShareFeature.Register(app);
        SuperDropPassOnFeature.Register(app);

        // a taller window so a picture shows the whole map (e2e only: the command exists only for the driver)
        app.TestCommands.Add(new TestCommandContribution("superdrop.e2e-resize", 95, (window, request) =>
        {
            if (window.Root?.XamlRoot?.ContentIslandEnvironment is { } island && Microsoft.UI.Windowing.AppWindow.GetFromWindowId(island.AppWindowId) is { } w)
                w.ResizeClient(new Windows.Graphics.SizeInt32(request.TryGetProperty("width", out var wi) ? wi.GetInt32() : 1100, request.TryGetProperty("height", out var h) ? h.GetInt32() : 1000));
            return Task.FromResult<object?>("done");
        }));

        // the clock moved on (the epoch of §20.3 is 15 minutes)
        app.TestCommands.Add(new TestCommandContribution("superdrop.e2e-bluetooth-clock", 94, (window, request) =>
        {
            SuperDropBluetoothCenter.For(window.Services).MoveClock(request.TryGetProperty("seconds", out var s) ? s.GetDouble() : 0);
            return Task.FromResult<object?>("done");
        }));
    }

    private static FrameworkElement Live(SettingsContext context, Func<FrameworkElement> build)
    {
        var service = SuperDropService.For(context.Services);
        var holder = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch, Content = build() };
        void Again() => holder.DispatcherQueue.TryEnqueue(() => holder.Content = build());
        service.Changed += Again;
        context.Shown += Again;
        context.Closed += () => { service.Changed -= Again; context.Shown -= Again; };
        return holder;
    }

    private static TextBlock Caption(string text, string id)
    {
        var block = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] };
        block.Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
        AutomationProperties.SetAutomationId(block, id);
        return block;
    }

    private static FrameworkElement Bluetooth(SettingsContext context)
    {
        var center = SuperDropBluetoothCenter.For(context.Services);
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(new TextBlock { Text = "Bluetooth", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] });
        var box = new CheckBox { Content = "Use Bluetooth to arrange the map", IsChecked = center.Enabled, MinWidth = 0 };
        AutomationProperties.SetAutomationId(box, "settings.superdrop.bluetooth");
        AutomationProperties.SetName(box, "Use Bluetooth to arrange the map");
        box.Click += (_, _) => center.SetEnabled(box.IsChecked == true);
        panel.Children.Add(box);
        panel.Children.Add(Caption("Bluetooth only finds out which computers are near and how far; it never carries a file. This PC listens only while the map is open, and shows itself the way “Who can see this PC” says.",
            "settings.superdrop.bluetooth-note"));
        if (center.ProblemText is { } problem)
        {
            panel.Children.Add(Caption(problem, "settings.superdrop.bluetooth-problem"));
            if (center.ProblemIsPermission)
            {
                var open = new Button { Content = "Open Windows Settings" };
                AutomationProperties.SetAutomationId(open, "settings.superdrop.bluetooth-open-settings");
                open.Click += (_, _) => center.OpenPrivacySettings();
                panel.Children.Add(open);
            }
        }
        var pass = SuperDropPassOnCenter.For(context.Services);
        var help = new CheckBox { Content = "Help pass signals on", IsChecked = pass.Help, IsEnabled = center.Enabled };
        AutomationProperties.SetAutomationId(help, "settings.superdrop.help-pass-on");
        AutomationProperties.SetName(help, "Help pass signals on");
        help.Click += (_, _) => pass.SetHelp(help.IsChecked == true);
        panel.Children.Add(help);
        panel.Children.Add(Caption(center.Enabled
            ? "Lets computers that cannot hear each other see one another through this PC. Only small messages are passed on, never a file, and this PC shows nothing about them."
            : "Turn on Bluetooth first.", "settings.superdrop.help-pass-on-note"));
        if (center.ListenOnlyText is { } listenOnly) panel.Children.Add(Caption(listenOnly, "settings.superdrop.bluetooth-listen-only"));
        return panel;
    }
}

/// <summary>The one place that starts the near lane's parts for an app (the centres exist once started; the radio only when the person asks).</summary>
public static class SuperDropNear
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<Services.AppServices, object> Started = [];

    public static void Start(Services.AppServices services)
    {
        if (Started.TryGetValue(services, out _)) return;
        Started.Add(services, new object());
        var bluetooth = SuperDropBluetoothCenter.For(services);
        SuperDropShareCenter.For(services);
        SuperDropPassOnCenter.For(services);
        bluetooth.Refresh();
    }

    public static IReadOnlyDictionary<string, object?> State(Services.AppServices services) => new Dictionary<string, object?>
    {
        ["bluetooth"] = SuperDropBluetoothCenter.For(services).TestState(),
        ["shareWifi"] = SuperDropShareCenter.For(services).TestState(),
        ["passOn"] = SuperDropPassOnCenter.For(services).TestState(),
    };
}
