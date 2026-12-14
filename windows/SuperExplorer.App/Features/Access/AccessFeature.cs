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
    public override void Register(AppRegistry app) =>
        app.PaneOverrides.Add(new PaneOverrideContribution(
            "access.folder-error", 10, pane => pane.Entries.State == LoadState.Failed, pane => new FolderErrorView(pane)));

    private sealed class FolderErrorView : IPaneView
    {
        private readonly TextBlock message = Line("pane.message", "BodyStrongTextBlockStyle");
        private readonly TextBlock detail = Line("pane.detail", "CaptionTextBlockStyle");
        // a control that can take the keyboard: without one, focus is nowhere in a pane with no rows
        private readonly ContentControl root;

        public FolderErrorView(PaneContext pane)
        {
            var panel = new StackPanel { Margin = new Thickness(24), Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            panel.Children.Add(message);
            panel.Children.Add(detail);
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
