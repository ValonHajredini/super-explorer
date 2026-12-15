using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using Windows.System;

namespace SuperExplorer.App.Features.Search;

/// <summary>
/// The search box at the right of the toolbar (Explorer's): a text box that searches as you type, and a button beside it for where to
/// look. Both only ask the window's <see cref="SearchStore"/>; the box follows the active pane (Esc, Back or an emptied box end the
/// search and the box is emptied with it). Esc in the box ends the search and gives the keyboard back to the files.
/// </summary>
public sealed class SearchBox
{
    private readonly WindowContext window;
    private readonly SearchStore store;
    private bool syncing;

    public TextBox Field { get; } = new()
    {
        Width = 200, Height = 32, PlaceholderText = "Search", VerticalContentAlignment = VerticalAlignment.Center,
    };
    public FrameworkElement Element { get; }

    public SearchBox(WindowContext window, SearchStore store)
    {
        this.window = window;
        this.store = store;
        AutomationProperties.SetAutomationId(Field, "search.field");
        AutomationProperties.SetName(Field, "Search");
        ToolTipService.SetToolTip(Field, "Search this folder and below (Ctrl+F)");

        var scope = new Button
        {
            Width = 28, Height = 32, Padding = new Thickness(0), IsTabStop = false, Background = null,
            BorderThickness = new Thickness(0), Content = new FontIcon { Glyph = "\uE70D", FontSize = 9 },
            Flyout = ScopeMenu(),
        };
        AutomationProperties.SetAutomationId(scope, "search.scope");
        AutomationProperties.SetName(scope, "Where to search");
        ToolTipService.SetToolTip(scope, "Where to search");

        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 0 };
        row.Children.Add(Field);
        row.Children.Add(scope);
        Element = row;

        Field.TextChanged += (_, _) =>
        {
            if (!syncing) store.SetText(window.Model.ActivePane.Id, Field.Text);
        };
        Field.PreviewKeyDown += (_, args) =>
        {
            if (args.Key != VirtualKey.Escape) return;
            args.Handled = true;
            Leave();
        };
        window.Model.PaneChanged += _ => Follow();
        window.Model.ActivePaneChanged += _ => Follow();
        store.Changed += Follow;
        Follow();
    }

    /// <summary>Ends the search (if there is one) and gives the keyboard to the files.</summary>
    public void Leave()
    {
        store.Cancel(window.Model.ActivePane.Id);
        if (!string.IsNullOrEmpty(Field.Text)) Field.Text = "";
        window.FocusActivePane?.Invoke();
    }

    public void Focus()
    {
        Field.Focus(FocusState.Programmatic);
        Field.SelectAll();
    }

    public bool HasFocus() =>
        Field.XamlRoot != null && ReferenceEquals(Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(Field.XamlRoot), Field);

    /// <summary>The box shows what the active pane searches for; a search that ended empties it.</summary>
    private void Follow()
    {
        var pane = window.Model.ActivePane;
        var text = pane.Search?.Text;
        if (text == null && string.IsNullOrWhiteSpace(Field.Text)) return;
        if (text == null || Field.Text != text)
        {
            syncing = true;
            Field.Text = text ?? "";
            syncing = false;
        }
    }

    private MenuFlyout ScopeMenu()
    {
        var menu = new MenuFlyout();
        void Item(string id, string title, Func<MenuFlyoutItem> make, string command)
        {
            var item = make();
            item.Text = title;
            AutomationProperties.SetAutomationId(item, id);
            item.Click += (_, _) => _ = window.RunAsync(command);
            menu.Items.Add(item);
        }
        foreach (var (key, scope) in new[] { ("subfolders", SearchScope.Subfolders), ("folder", SearchScope.Folder), ("pc", SearchScope.ThisPc) })
            Item("search.scope:" + key, SearchText.ScopeTitle(scope), () => new RadioMenuFlyoutItem { GroupName = "search-scope" }, "search.scope." + key);
        menu.Items.Add(new MenuFlyoutSeparator());
        Item("search.skip", "Skip heavy folders (node_modules, .git, bin, obj…)", () => new ToggleMenuFlyoutItem(), "search.skip-heavy");
        menu.Opening += (_, _) =>
        {
            var spec = window.Model.ActivePane.Search;
            var scope = spec?.Scope ?? store.DefaultScope;
            var current = "search.scope:" + scope switch { SearchScope.Folder => "folder", SearchScope.ThisPc => "pc", _ => "subfolders" };
            foreach (var line in menu.Items)
            {
                var id = AutomationProperties.GetAutomationId(line);
                if (line is RadioMenuFlyoutItem radio) radio.IsChecked = id == current;
                else if (line is ToggleMenuFlyoutItem toggle) toggle.IsChecked = spec?.SkipHeavy ?? store.DefaultSkipHeavy;
            }
        };
        return menu;
    }
}
