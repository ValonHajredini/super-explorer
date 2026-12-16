using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Chrome;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Settings;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Terminal;

/// <summary>
/// A terminal inside the window (w_41): a pane whose view is a shell. Ctrl+` goes between the files and the tab's terminal,
/// "Open terminal here" opens one in a folder. The rules are Core's <c>Terminal/</c>; see "Terminal" in windows\README.md.
/// </summary>
public sealed class TerminalFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        app.Views.Add(new ViewContribution(PaneViewModes.Terminal, 90, "Terminal", pane => new TerminalView(pane)));

        // one invisible element per tab: it tells the service the tab is there
        app.Overlays.Add(new OverlayContribution("terminal.host", 90, window =>
        {
            TerminalService.For(window.Services).Register(window);
            return null;
        }));

        app.Commands.Add(new Command("terminal.toggle", 700, "Terminal", c => Toggle(c))
        {
            Keys = KeyChord.Parse("ctrl+`"),
            KeysWorkInText = true,
            Menu = new MenuPlacement("View", 13),
            Checked = c => !c.Pane.ListsFolder,
        });
        app.Commands.Add(new Command("terminal.new-pane", 701, "Open terminal in new pane", c => Open(c.Window, c.Path, c.PaneId, newPane: true))
        {
            Menu = new MenuPlacement("View", 13),
        });
        app.Commands.Add(new Command("terminal.open-here", 702, "Open terminal here", c => Open(c.Window, Here(c), c.PaneId, newPane: false))
        {
            Menu = new MenuPlacement("File", 3),
        });
        app.Commands.Add(new Command("terminal.follow", 703, "Terminal follows the folder", c =>
        {
            var service = TerminalService.For(c.Window.Services);
            service.Settings = service.Settings with { Follow = !service.Settings.Follow };
            return Task.CompletedTask;
        })
        {
            Menu = new MenuPlacement("View", 13),
            Checked = c => TerminalService.For(c.Window.Services).Settings.Follow,
        });

        var order = 710;
        foreach (var (id, title, keys, run) in new (string, string, string?, Func<TerminalView, Task>)[]
        {
            ("terminal.copy", "Copy", null, view => { view.Copy(); return Task.CompletedTask; }),
            ("terminal.paste", "Paste", null, view => view.PasteAsync()),
            ("terminal.select-all", "Select all", null, view => { view.SelectAll(); return Task.CompletedTask; }),
            ("terminal.clear", "Clear", null, view => { view.Clear(); return Task.CompletedTask; }),
        })
        {
            var action = run;
            app.Commands.Add(new Command(id, order++, title, c => View(c) is { } view ? action(view) : Task.CompletedTask)
            {
                Menu = new MenuPlacement("Edit", 9, "Terminal"),
                When = c => !c.Pane.ListsFolder,
                Keys = KeyChord.Parse(keys),
            });
        }

        app.ContextMenuItems.Add(new ContextMenuContribution("terminal-here", 42, ContextMenuGroup.Extras, MenuTarget.Items)
        {
            Command = "terminal.open-here",
            When = c => c.Selection is [{ IsDirectory: true }],
        });
        app.ContextMenuItems.Add(new ContextMenuContribution("terminal-here-background", 42, ContextMenuGroup.Extras, MenuTarget.Background)
        {
            Command = "terminal.open-here",
        });

        app.SettingsSections.Add(new SettingsSectionContribution("terminal", 60, "general", SettingsSection));
        app.TestStates.Add(new TestStateContribution("terminal", 90, Describe));
    }

    private static TerminalView? View(CommandContext c) => TerminalService.For(c.Window.Services).Find(c.PaneId)?.View;

    /// <summary>The one selected folder, else the folder of the pane.</summary>
    private static string Here(CommandContext c) =>
        c.Pane.ListsFolder && c.Selection is [{ IsDirectory: true } folder] ? folder.Path : c.Path;

    public static async Task Open(WindowContext window, string folder, PaneId from, bool newPane)
    {
        if (window.Model.OpenTerminal(folder, from, newPane) is not { } pane)
        {
            await window.TellAsync("No room for a terminal", "A tab holds at most four panes. Close one first.");
            return;
        }
        Focus(window, pane);
    }

    /// <summary>Gives the pane the keyboard once its view is in the window.</summary>
    private static void Focus(WindowContext window, PaneId pane) =>
        TerminalService.For(window.Services).Queue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            if (!window.IsClosed && window.Model.ActiveTab.ActivePaneId == pane) window.FocusActivePane?.Invoke();
        });

    /// <summary>Ctrl+`: from the files to the tab's terminal (made when there is none), from a terminal back to its files.</summary>
    private static Task Toggle(CommandContext c)
    {
        var window = c.Window;
        if (!c.Pane.ListsFolder)
        {
            Focus(window, window.Model.FilePane(c.PaneId));
            return Task.CompletedTask;
        }
        if (window.Model.ActiveTab.NearestTerminal(c.PaneId) is { } terminal)
        {
            window.Model.ActivatePane(terminal);
            Focus(window, terminal);
            return Task.CompletedTask;
        }
        return Open(window, c.Path, c.PaneId, newPane: false);
    }

    private static FrameworkElement SettingsSection(SettingsContext context)
    {
        var service = TerminalService.For(context.Services);
        var panel = new StackPanel { Spacing = 4 };
        panel.Children.Add(new TextBlock { Text = "Terminal", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] });
        var distros = context.Services.Environment.IsE2E ? [] : WslDistributions.Installed();
        var distro = new ComboBox { Header = "Distribution", MinWidth = 200, ItemsSource = distros };
        AutomationProperties.SetAutomationId(distro, "settings.terminal.distro");
        var suppress = true;
        foreach (var (kind, text) in new[] { (ShellKind.PowerShell, "PowerShell"), (ShellKind.Cmd, "Command Prompt"), (ShellKind.Wsl, "WSL") })
        {
            var button = new RadioButton { Content = text, GroupName = "terminal.shell", IsChecked = service.Settings.Shell == kind };
            AutomationProperties.SetAutomationId(button, "settings.terminal.shell:" + kind.ToString().ToLowerInvariant());
            AutomationProperties.SetName(button, text);
            var chosen = kind;
            button.Checked += (_, _) =>
            {
                distro.IsEnabled = chosen == ShellKind.Wsl;
                if (!suppress) service.Settings = service.Settings with { Shell = chosen };
            };
            panel.Children.Add(button);
        }
        distro.IsEnabled = service.Settings.Shell == ShellKind.Wsl;
        distro.SelectedItem = service.Settings.Distro;
        distro.SelectionChanged += (_, _) =>
        {
            if (!suppress && distro.SelectedItem is string name) service.Settings = service.Settings with { Distro = name };
        };
        panel.Children.Add(distro);
        var follow = new CheckBox { Content = "The terminal follows the folder of the files beside it", IsChecked = service.Settings.Follow };
        AutomationProperties.SetAutomationId(follow, "settings.terminal.follow");
        follow.Click += (_, _) => service.Settings = service.Settings with { Follow = follow.IsChecked == true };
        panel.Children.Add(follow);
        panel.Children.Add(new TextBlock
        {
            Text = "A change of shell applies to terminals opened from now on.", TextWrapping = TextWrapping.Wrap,
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
        });
        suppress = false;
        return panel;
    }

    private static object Describe(WindowContext window)
    {
        var service = TerminalService.For(window.Services);
        var panes = window.Model.ActiveTab.Panes;
        return new
        {
            shell = service.Settings.Shell.ToString(),
            follow = service.Settings.Follow,
            sessions = service.Sessions.Count,
            asking = TerminalCloseGuard.IsAsking,
            terminals = panes.Select((p, i) => (Pane: p, Number: i + 1)).Where(p => !p.Pane.ListsFolder).Select(p =>
            {
                var s = service.Find(p.Pane.Id);
                return new
                {
                    number = p.Number, id = p.Pane.Id.Raw, active = p.Pane.Id == window.Model.ActiveTab.ActivePaneId,
                    folder = p.Pane.Path, pid = s?.ProcessId ?? 0, running = s?.Running ?? false, busy = s?.Busy ?? false,
                    atPrompt = s?.Status.AtPrompt ?? false, lineClean = s?.Status.LineClean ?? false,
                    kind = s?.Kind.ToString(), command = s?.Command, columns = s?.Columns ?? 0, rows = s?.Rows ?? 0,
                    ready = s?.View?.IsReady ?? false, screen = s?.Screen ?? "", selection = s?.Selection ?? "",
                };
            }).ToList(),
        };
    }
}
