using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.StatusBar;

/// <summary>"7 items" for the active pane.</summary>
public sealed class StatusBarFeature : Feature
{
    public override void Register(AppRegistry app) =>
        app.StatusItems.Add(new StatusItemContribution("status.item-count", 10, StatusRegion.Left, ItemCount));

    private static FrameworkElement ItemCount(WindowContext window)
    {
        var text = new TextBlock { Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] };
        AutomationProperties.SetAutomationId(text, "status.item-count");
        void Show()
        {
            var entries = window.Model.Entries(window.Model.ActivePane.Id);
            text.Text = entries.State == LoadState.Loaded ? Formatting.ItemCount(entries.Entries.Count) : "";
        }
        window.Model.PaneChanged += _ => Show(); // lives as long as the window and its model
        Show();
        return text;
    }
}
