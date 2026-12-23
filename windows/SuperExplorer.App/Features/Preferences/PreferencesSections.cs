using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Settings;
using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Preferences;

/// <summary>The controls of the Settings pages. Each follows the store (also when a change comes from elsewhere) and never remembers a value of its own.</summary>
internal static class PreferencesSections
{
    private static T Named<T>(T element, string id, string name) where T : DependencyObject
    {
        AutomationProperties.SetAutomationId(element, id);
        AutomationProperties.SetName(element, name);
        return element;
    }

    private static TextBlock Caption(string text, string id)
    {
        var block = new TextBlock
        {
            Text = text, TextWrapping = TextWrapping.Wrap, Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
        };
        AutomationProperties.SetAutomationId(block, id);
        return block;
    }

    private static TextBlock Heading(string text) =>
        new() { Text = text, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] };

    /// <summary>A group of radio buttons that follows a value: <paramref name="read"/> says which one is on, a click calls <paramref name="choose"/>.</summary>
    private static (StackPanel Panel, Action Refresh) Radios(
        SettingsContext context, string heading, string prefix, (string Key, string Text)[] choices,
        Func<AppPreferences, string> read, Func<string, bool> choose)
    {
        var panel = new StackPanel { Spacing = 2 };
        panel.Children.Add(Heading(heading));
        var buttons = new Dictionary<string, RadioButton>();
        var suppress = false;
        foreach (var (key, text) in choices)
        {
            var button = Named(new RadioButton { Content = text, GroupName = prefix }, prefix + ":" + key, text);
            button.Checked += (_, _) =>
            {
                if (suppress) return;
                // a choice that cannot be made (a folder never picked) puts the radio buttons back as they were
                if (!choose(key)) Refresh();
            };
            buttons[key] = button;
            panel.Children.Add(button);
        }
        void Refresh()
        {
            suppress = true;
            var current = read(context.Services.Preferences.Current);
            foreach (var (key, button) in buttons) button.IsChecked = key == current;
            suppress = false;
        }
        return (panel, Refresh);
    }

    private static void Follow(SettingsContext context, Action refresh)
    {
        // while the window lives: the store outlives it, so the handler goes with the window (Shown is raised only by it)
        context.Shown += refresh;
        Action<AppPreferences, AppPreferences> changed = (_, _) => refresh();
        context.Services.Preferences.Changed += changed;
        context.Closed += () => context.Services.Preferences.Changed -= changed;
        refresh();
    }

    // MARK: new windows and tabs

    public static FrameworkElement NewWindows(SettingsContext context)
    {
        var store = context.Services.Preferences;
        (string, string)[] choices = [("current", "Current folder"), ("home", "Home folder"), ("folder", "A folder I choose")];
        var radios = Radios(context, "New windows and tabs open", "settings.new-windows", choices,
            p => p.NewWindows.ToString().ToLowerInvariant(),
            key =>
            {
                if (key == "folder" && store.Current.Folder == null)
                {
                    _ = ChooseAsync(context, makeChosen: true);
                    return false;
                }
                store.Update(p => p with { NewWindows = key switch { "home" => NewWindowFolder.Home, "folder" => NewWindowFolder.Folder, _ => NewWindowFolder.Current } });
                return true;
            });

        var folder = Named(new TextBlock { TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center }, "settings.new-windows.folder", "Chosen folder");
        var choose = Named(new Button { Content = "Choose…" }, "settings.new-windows.choose", "Choose a folder");
        choose.Click += (_, _) => _ = ChooseAsync(context, makeChosen: true);
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Margin = new Thickness(28, 0, 0, 0) };
        row.Children.Add(choose);
        row.Children.Add(folder);

        var missing = Caption("", "settings.new-windows.note");
        var stack = new StackPanel { Spacing = 6 };
        stack.Children.Add(radios.Panel);
        stack.Children.Add(row);
        stack.Children.Add(missing);
        Follow(context, () =>
        {
            radios.Refresh();
            var chosen = store.Current.Folder;
            folder.Text = chosen ?? "No folder chosen";
            ToolTipService.SetToolTip(folder, chosen);
            // a chosen folder that is gone is said at once, not only when a window needs it
            missing.Text = "";
            if (chosen != null && store.Current.NewWindows == NewWindowFolder.Folder)
                _ = Task.Run(() => Directory.Exists(PathUtil.ForApi(chosen))).ContinueWith(t =>
                    stack.DispatcherQueue.TryEnqueue(() => missing.Text = t.Result ? "" : "This folder is gone. New windows and tabs open on the current folder."));
        });
        return stack;
    }

    /// <summary>Asks for a folder (the system's picker; a file under <c>SE_E2E=1</c>) and keeps it as the chosen one.</summary>
    private static async Task ChooseAsync(SettingsContext context, bool makeChosen)
    {
        var chosen = await FolderPick.AskAsync(context.Services);
        if (chosen == null) { context.RaiseChanged(); return; } // cancelled: the radio buttons go back
        context.Services.Preferences.Update(p => p with { Folder = PathUtil.Normalize(chosen), NewWindows = makeChosen ? NewWindowFolder.Folder : p.NewWindows });
    }

    // MARK: default view

    public static FrameworkElement DefaultView(SettingsContext context, AppRegistry registry)
    {
        var store = context.Services.Preferences;
        var choices = new List<(string, string)> { ("same", "Same as the tab it opens from") };
        choices.AddRange(registry.Views.Items.Where(v => PaneViewModes.IsFolderView(v.Id)).Select(v => (v.Id, v.Label)));
        var radios = Radios(context, "New tabs and windows start in", "settings.default-view", choices.ToArray(),
            p => p.DefaultView is { } id && PaneViewModes.IsFolderView(id) && registry.Views[id] != null ? id : "same",
            key =>
            {
                store.Update(p => p with { DefaultView = key == "same" ? null : key });
                return true;
            });
        var note = Caption("A folder you left in another view opens in that view.", "settings.default-view.note");
        var stack = new StackPanel { Spacing = 6 };
        stack.Children.Add(radios.Panel);
        stack.Children.Add(note);
        Follow(context, radios.Refresh);
        return stack;
    }

    // MARK: files

    public static FrameworkElement Files(SettingsContext context)
    {
        var store = context.Services.Preferences;
        var hidden = Named(new CheckBox { Content = "Show hidden files" }, "settings.show-hidden", "Show hidden files");
        var extensions = Named(new CheckBox { Content = "Show file extensions" }, "settings.show-extensions", "Show file extensions");
        var suppress = false;
        hidden.Click += (_, _) => { if (!suppress) store.Update(p => p with { ShowHidden = hidden.IsChecked == true }); };
        extensions.Click += (_, _) => { if (!suppress) store.Update(p => p with { ShowExtensions = extensions.IsChecked == true }); };
        var note = Caption("Hidden files are shown faded. Ctrl+H changes one tab only; this changes every open tab.", "settings.show-hidden.note");
        var stack = new StackPanel { Spacing = 6 };
        stack.Children.Add(Heading("Files"));
        stack.Children.Add(hidden);
        stack.Children.Add(note);
        stack.Children.Add(extensions);
        Follow(context, () =>
        {
            suppress = true;
            hidden.IsChecked = store.Current.ShowHidden;
            extensions.IsChecked = store.Current.ShowExtensions;
            suppress = false;
        });
        return stack;
    }

    // MARK: start at sign-in

    public static FrameworkElement Startup(SettingsContext context)
    {
        var startup = context.Services.Startup;
        var box = Named(new CheckBox { Content = "Start Super Explorer when I sign in" }, "settings.start-at-sign-in", "Start at sign-in");
        var note = Caption("", "settings.start-at-sign-in.note");
        var suppress = false;
        box.Click += async (_, _) =>
        {
            if (suppress) return;
            var on = box.IsChecked == true;
            var command = "\"" + (Environment.ProcessPath ?? "SuperExplorer.exe") + "\"";
            var error = await Task.Run(() => startup.Set(on, command));
            note.Text = error ?? "";
            Refresh();
        };
        void Refresh()
        {
            suppress = true;
            box.IsChecked = startup.IsEnabled(); // the entry is the truth, never a remembered value
            suppress = false;
        }
        context.Shown += Refresh;
        Refresh();
        var stack = new StackPanel { Spacing = 6 };
        stack.Children.Add(Heading("Startup"));
        stack.Children.Add(box);
        stack.Children.Add(note);
        return stack;
    }

    // MARK: sidebar

    public static FrameworkElement Sidebar(SettingsContext context)
    {
        var store = context.Services.Preferences;
        var stack = new StackPanel { Spacing = 6 };
        stack.Children.Add(Heading("Show in the sidebar"));
        var boxes = new Dictionary<string, CheckBox>();
        var suppress = false;
        foreach (var (id, title) in PreferencesFeature.SwitchableSections)
        {
            var box = Named(new CheckBox { Content = title }, "settings.sidebar:" + id, title);
            box.Click += (_, _) => { if (!suppress) store.Update(p => p.WithSection(id, box.IsChecked == true)); };
            boxes[id] = box;
            stack.Children.Add(box);
        }
        stack.Children.Add(Caption("Favorites is always there.", "settings.sidebar.note"));
        Follow(context, () =>
        {
            suppress = true;
            foreach (var (id, box) in boxes) box.IsChecked = store.Current.ShowsSection(id);
            suppress = false;
        });
        return stack;
    }
}
