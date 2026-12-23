using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Settings;
using SuperExplorer.App.Model;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Helper;

namespace SuperExplorer.App.Features.SuperDrop.Helper;

/// <summary>
/// "Receive files when Super Explorer is closed" (w_56 · NB3b): the switch in Settings ▸ Super Drop, one dismissible line on the map, and the commands behind them.
/// <b>Off until the person turns it on.</b> The helper itself is <see cref="SuperDropHelperHost"/>; this is only what the app shows and does about it.
/// </summary>
public sealed class SuperDropBackgroundFeature : Feature
{
    private const string LineId = "superdrop.background-line";
    private static SettingsContext? settings;

    public override void Register(AppRegistry app)
    {
        app.SettingsSections.Add(new SettingsSectionContribution("superdrop.background", 35, "superdrop", Section));

        // the map's one line, and the marker the helper's "Super Drop settings…" leaves (read at the first window, and while the app runs)
        app.Overlays.Add(new OverlayContribution("superdrop.background.host", 92, window =>
        {
            var service = SuperDropService.For(window.Services);
            services = window.Services;
            SuperDropAppHandOver.BeforeRelease ??= service.WithdrawForHandOverAsync;
            var ui = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
            void Refresh() => ui.TryEnqueue(UpdateLine);
            service.Changed += Refresh;
            window.WhenClosed(() => service.Changed -= Refresh);
            UpdateLine();
            WatchMarker(window);
            return null;
        }));

        app.Commands.Add(new Command("superdrop.background.on", 650, "Receive files when Super Explorer is closed", _ => Set(true)) { When = _ => !SuperDropAppHandOver.Switch.ReceiveWhenClosed });
        app.Commands.Add(new Command("superdrop.background.off", 651, "Don’t receive files when Super Explorer is closed", _ => Set(false)) { When = _ => SuperDropAppHandOver.Switch.ReceiveWhenClosed });

        SuperDropSeams.StateExtras.Add(new SuperDropStateContribution("superdrop.background", 95, window => new Dictionary<string, object?> { ["background"] = Describe(window) }));
    }

    private static Task Set(bool on)
    {
        var problem = SuperDropAppHandOver.SetSwitch(on);
        SuperDropSeams.Refresh();
        UpdateLine();
        return problem is null ? Task.CompletedTask : Task.CompletedTask;
    }

    private static object Describe(WindowContext window)
    {
        var switchState = SuperDropAppHandOver.Switch;
        var userData = window.Services.Environment.UserData;
        return new
        {
            on = switchState.ReceiveWhenClosed, lineDismissed = switchState.LineDismissed,
            runValue = SuperDropAppHandOver.Begun ? SuperDropAppHandOver.RunValue.Read() : null,
            runKind = SuperDropAppHandOver.Begun ? SuperDropAppHandOver.RunValue.Kind : null,
            helperRunning = SuperDropHelperProcess.IsRunning(userData), problem = SuperDropAppHandOver.LastProblem,
            startedHelpers = SuperDropAppHandOver.StartedHelpers, waitedForHelper = SuperDropAppHandOver.WaitedForHelper,
            line = lineShown,
            ready = new
            {
                wanted = SuperDropReadyInBackground.Wanted, windowExists = SuperDropReadyInBackground.WindowExists, windowWrites = SuperDropReadyInBackground.WindowWrites,
                windowRemovals = SuperDropReadyInBackground.WindowRemovals, windowRows = SuperDropReadyInBackground.WindowRows, lastReason = SuperDropReadyInBackground.LastReason,
                cacheExists = File.Exists(Path.Combine(userData, "superdrop", "helper-cache.json")),
                cachedDrawn = SuperDropService.For(window.Services).CachedDrawn, cachedLive = SuperDropService.For(window.Services).Peers.Where(p => SuperDropService.For(window.Services).IsCachedOnly(p.Id)).Select(p => p.Id.Text).ToList(),
            },
        };
    }

    // ---- the map's line

    private static bool lineShown;
    private static SuperExplorer.App.Services.AppServices? services;

    private static void UpdateLine()
    {
        var switchState = SuperDropAppHandOver.Switch;
        var used = services is not null && SuperDropService.For(services).IsInUse;
        if (used && !switchState.ReceiveWhenClosed && !switchState.LineDismissed)
        {
            lineShown = true;
            SuperDropSeams.Post(new SuperDropNotice(LineId, 40, SuperDropBackgroundText.Line, "\uE72C")
            {
                Buttons = [new SuperDropNoticeButton(LineId + ".turn-on", "Turn on", () => { _ = Set(true); })],
                Dismiss = () => { SuperDropAppHandOver.DismissLine(); UpdateLine(); },
            });
        }
        else if (lineShown)
        {
            lineShown = false;
            SuperDropSeams.Withdraw(LineId);
        }
    }

    // ---- "Super Drop settings…" from the helper

    private static FileSystemWatcher? watcher;

    private static void WatchMarker(WindowContext window)
    {
        if (watcher is not null || !SuperDropAppHandOver.Begun) return;
        var folder = Path.Combine(window.Services.Environment.UserData, "superdrop");
        try { Directory.CreateDirectory(folder); } catch (IOException) { return; }
        var queue = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        void Open()
        {
            var marker = Path.Combine(folder, SuperDropHandOverNames.OpenSettingsMarker);
            try { if (!File.Exists(marker)) return; File.Delete(marker); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return; }
            queue.TryEnqueue(() => SettingsWindowHost.Show(window.Services, window.Registry, "superdrop"));
        }
        watcher = new FileSystemWatcher(folder, SuperDropHandOverNames.OpenSettingsMarker) { EnableRaisingEvents = true };
        watcher.Created += (_, _) => Open();
        Open(); // the helper may have left it while the app started
    }

    // ---- Settings ▸ Super Drop

    private static FrameworkElement Section(SettingsContext context)
    {
        settings = context;
        var holder = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        void Fill() => holder.Content = Build(context);
        Fill();
        void Again() => holder.DispatcherQueue.TryEnqueue(Fill);
        var service = SuperDropService.For(context.Services);
        service.Changed += Again;
        context.Shown += Again;
        context.Closed += () => { service.Changed -= Again; context.Shown -= Again; };
        return holder;
    }

    private static FrameworkElement Build(SettingsContext context)
    {
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(new TextBlock { Text = "When Super Explorer is closed", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] });
        var on = SuperDropAppHandOver.Switch.ReceiveWhenClosed;
        var box = new CheckBox { Content = "Receive files when Super Explorer is closed", IsChecked = on, MinWidth = 0 };
        AutomationProperties.SetAutomationId(box, "settings.superdrop.background");
        AutomationProperties.SetName(box, "Receive files when Super Explorer is closed");
        box.Click += (_, _) =>
        {
            var wanted = box.IsChecked == true;
            var problem = SuperDropAppHandOver.SetSwitch(wanted);
            if (problem is not null) context.RaiseChanged(); // Windows refused: put the box back, the sentence stays below
            SuperDropSeams.Refresh();
            UpdateLine();
        };
        panel.Children.Add(box);
        panel.Children.Add(Caption(on
            ? "A small icon in the notification area keeps this PC ready to receive. Turn it off here, or from the icon’s menu."
            : SuperDropBackgroundText.Note, "settings.superdrop.background-note"));
        if (SuperDropAppHandOver.LastProblem is { } problem2) panel.Children.Add(Caption(problem2, "settings.superdrop.background-problem"));
        return panel;
    }

    private static TextBlock Caption(string text, string id)
    {
        var block = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] };
        block.Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"];
        AutomationProperties.SetAutomationId(block, id);
        return block;
    }
}

/// <summary>The words (Windows says "starts at sign-in", not "login item").</summary>
internal static class SuperDropBackgroundText
{
    public const string Line = "Receive files even when Super Explorer is closed: a small icon in the notification area keeps this PC ready.";
    public const string Note = "Off. Nothing runs when Super Explorer is closed. Turning this on starts a small helper at sign-in; you can turn it off here or from its icon.";
}
