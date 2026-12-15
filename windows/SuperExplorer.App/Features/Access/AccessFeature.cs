using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Access;

/// <summary>A folder that cannot be listed takes the pane's place with a sentence saying why.</summary>
public sealed class AccessFeature : Feature
{
    /// <summary>Already running as administrator: there is nothing more to retry as.</summary>
    private static readonly bool IsElevated = new System.Security.Principal.WindowsPrincipal(
        System.Security.Principal.WindowsIdentity.GetCurrent()).IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);

    public override void Register(AppRegistry app)
    {
        app.PaneOverrides.Add(new PaneOverrideContribution(
            "access.folder-error", 10, pane => pane.Entries.State == LoadState.Failed, pane => new FolderErrorView(pane)));

        // never run by itself: only the button (or this command) starts it, and Windows still asks the user
        app.Commands.Add(new Command("access.retry-as-administrator", 95, "Retry as administrator", async context =>
        {
            var why = ElevatedRelaunch.Start(context.Window.Services, context.Path);
            if (why != null) await context.Window.TellAsync("Retry as administrator", why);
        })
        {
            When = context => !IsElevated && context.Window.Model.Entries(context.PaneId) is { State: LoadState.Failed, Error.CanRetryAsAdministrator: true },
        });

        app.TestStates.Add(new TestStateContribution("access", 80, window => new
        {
            screens = window.Model.State.Tabs.SelectMany(t => t.Panes)
                .Where(p => window.Model.Entries(p.Id).State == LoadState.Failed)
                .Select(p => new
                {
                    path = p.Path, kind = window.Model.Entries(p.Id).Error?.Kind.ToString(), message = window.Model.Entries(p.Id).Error?.Message,
                    detail = window.Model.Entries(p.Id).Error?.Detail, canRetryAsAdministrator = window.Model.Entries(p.Id).Error?.CanRetryAsAdministrator,
                }).ToList(),
            adminAsked = ElevatedRelaunch.Asked,
        }));
    }

    private sealed class FolderErrorView : IPaneView
    {
        private readonly TextBlock message = Line("pane.message", "BodyStrongTextBlockStyle");
        private readonly TextBlock detail = Line("pane.detail", "CaptionTextBlockStyle");
        // a control that can take the keyboard: without one, focus is nowhere in a pane with no rows
        private readonly ContentControl root;
        private readonly Button admin;

        public FolderErrorView(PaneContext pane)
        {
            var panel = new StackPanel { Margin = new Thickness(24), Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            panel.Children.Add(message);
            panel.Children.Add(detail);
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 8, 0, 0) };
            var retry = Button("Try again", "access.retry", () => pane.Window.RunAsync("view.refresh", pane.PaneId));
            admin = Button("Retry as administrator", "access.retry-admin", () => pane.Window.RunAsync("access.retry-as-administrator", pane.PaneId));
            buttons.Children.Add(retry);
            buttons.Children.Add(admin);
            panel.Children.Add(buttons);
            root = new ContentControl
            {
                Content = panel, IsTabStop = true,
                HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch,
            };
            AutomationProperties.SetAutomationId(root, "pane.error");
            void Show()
            {
                var error = pane.Entries.Error;
                message.Text = error?.Message ?? "";
                detail.Text = error?.Detail ?? "";
                detail.Visibility = error?.Detail == null ? Visibility.Collapsed : Visibility.Visible;
                // only where it can help (Windows said no to this user), and never when this already is the administrator's copy
                admin.Visibility = error is { CanRetryAsAdministrator: true } && !IsElevated ? Visibility.Visible : Visibility.Collapsed;
            }
            void Changed(PaneId id)
            {
                if (id == pane.PaneId) Show();
            }
            root.Loaded += (_, _) => { pane.Window.Model.PaneChanged += Changed; Show(); };
            root.Unloaded += (_, _) => pane.Window.Model.PaneChanged -= Changed;
            Show();
        }

        public FrameworkElement Element => root;
        public void FocusContent() => root.Focus(FocusState.Programmatic);

        private static Button Button(string label, string id, Func<Task> run)
        {
            var button = new Button { Content = label };
            AutomationProperties.SetAutomationId(button, id);
            button.Click += async (_, _) => await run();
            return button;
        }

        private static TextBlock Line(string id, string style)
        {
            var text = new TextBlock
            {
                Style = (Style)Application.Current.Resources[style],
                TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center,
            };
            AutomationProperties.SetAutomationId(text, id);
            return text;
        }
    }
}
