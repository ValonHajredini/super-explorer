using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;

namespace SuperExplorer.App.Chrome;

/// <summary>One line of a toolbar dropdown: the command it runs, its words, and the picture the button shows while it is the chosen one.</summary>
public sealed record DropdownOption(string Command, string Title, string Tip, Func<FrameworkElement> Picture, IconElement? MenuIcon = null);

/// <summary>
/// A toolbar choice out of several as a dropdown: a button showing the chosen option's picture, and a menu of radio lines. Every line
/// runs its command, so the menu bar, the keys and the toolbar stay one thing.
/// </summary>
public static class ToolbarDropdown
{
    public static FrameworkElement Build(WindowContext window, string id, string name, IReadOnlyList<DropdownOption> options,
        Func<int> chosen, Action<Action> follow)
    {
        var button = new DropDownButton { Height = 32, Padding = new Thickness(8, 0, 8, 0), IsTabStop = false };
        var menu = new MenuFlyout();
        var lines = new List<RadioMenuFlyoutItem>();
        foreach (var option in options)
        {
            var line = new RadioMenuFlyoutItem { Text = option.Title, GroupName = id, Icon = option.MenuIcon };
            AutomationProperties.SetAutomationId(line, "toolbar." + option.Command);
            AutomationProperties.SetName(line, option.Title);
            var command = option.Command;
            line.Click += async (_, _) =>
            {
                await window.RunAsync(command);
                Show(); // a click on the one already chosen un-checks it: check it again
                window.FocusActivePane?.Invoke();
            };
            lines.Add(line);
            menu.Items.Add(line);
        }
        button.Flyout = menu;
        AutomationProperties.SetAutomationId(button, "toolbar." + id);

        void Show()
        {
            var at = Math.Clamp(chosen(), 0, options.Count - 1);
            for (var i = 0; i < lines.Count; i++) lines[i].IsChecked = i == at;
            button.Content = options[at].Picture();
            AutomationProperties.SetName(button, $"{name}: {options[at].Title}");
            ToolTipService.SetToolTip(button, $"{name}: {options[at].Title} — {options[at].Tip}");
        }
        follow(Show);
        Show();
        return button;
    }
}
