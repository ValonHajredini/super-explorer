using System.Text.Json;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Features.Settings;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// Settings ▸ Super Drop (§16, §17.6): who can see this PC, this PC's name and colour, where received files go, and the lists of trusted and
/// blocked computers. Every control is the service's own state: nothing is kept here.
/// </summary>
internal static class SuperDropSettingsSections
{
    private static readonly string[] Hues = [.. SuperDropIdenticon.HueNames];

    public static void Register(AppRegistry app)
    {
        app.SettingsPages.Add(new SettingsPageContribution("superdrop", 40, "Super Drop"));
        app.SettingsSections.Add(new SettingsSectionContribution("superdrop.visibility", 10, "superdrop", c => Live(c, () => Visibility(c))));
        app.SettingsSections.Add(new SettingsSectionContribution("superdrop.profile", 20, "superdrop", Profile));
        app.SettingsSections.Add(new SettingsSectionContribution("superdrop.receive", 30, "superdrop", c => Live(c, () => Receive(c))));
        app.SettingsSections.Add(new SettingsSectionContribution("superdrop.trust", 40, "superdrop", c => Live(c, () => Trust(c))));
    }

    /// <summary>A block that is made again when the service says something changed (and when the window comes forward), never while its controls are used.</summary>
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

    private static TextBlock Heading(string text) =>
        new() { Text = text, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] };

    // ---- who can see this PC

    private static FrameworkElement Visibility(SettingsContext context)
    {
        var service = SuperDropService.For(context.Services);
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(Heading("Who can see this PC"));
        if (!service.Started)
        {
            panel.Children.Add(Caption("Super Drop starts the first time you open it. Open it from the sidebar or Go ▸ Super Drop.", "settings.superdrop.not-started"));
            return panel;
        }
        var radios = new RadioButtons { Header = null };
        AutomationProperties.SetAutomationId(radios, "settings.superdrop.visibility");
        AutomationProperties.SetName(radios, "Who can see this PC");
        foreach (var mode in new[] { SuperDropVisibility.Everyone, SuperDropVisibility.Trusted, SuperDropVisibility.Nobody })
        {
            var item = new RadioButton { Content = mode.ChoiceText(), Tag = mode, IsChecked = service.Visibility == mode, GroupName = "superdrop.visibility" };
            AutomationProperties.SetAutomationId(item, "settings.superdrop.visibility:" + mode.Token());
            AutomationProperties.SetName(item, mode.ChoiceText());
            var chosen = mode;
            item.Click += (_, _) => service.SetVisibility(chosen);
            panel.Children.Add(item);
        }
        panel.Children.Add(Caption(service.VisibilityState.HiddenByPublicNetwork
            ? "Windows calls this network Public, so this PC is hidden here until you choose. Your choice is remembered for this network."
            : "This choice is remembered for this network.", "settings.superdrop.visibility-note"));
        return panel;
    }

    // ---- name and colour

    private static FrameworkElement Profile(SettingsContext context)
    {
        var service = SuperDropService.For(context.Services);
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(Heading("This PC"));
        var name = new TextBox
        {
            Header = "Name", PlaceholderText = Environment.MachineName, Text = service.Profile.Name ?? "", Width = 240, HorizontalAlignment = HorizontalAlignment.Left,
        };
        AutomationProperties.SetAutomationId(name, "settings.superdrop.name");
        AutomationProperties.SetName(name, "Name of this PC for Super Drop");
        var note = Caption("", "settings.superdrop.name-note");
        void Note() => note.Text = SuperDropProfile.IsAtLimit(name.Text)
            ? "That is as long as a name can be (63 bytes)."
            : "Other computers see this name. Leave it empty to use the PC’s own name.";
        Note();
        var debounce = context.Services.Environment.IsE2E ? TimeSpan.FromMilliseconds(150) : TimeSpan.FromMilliseconds(500);
        DispatcherQueueTimer? timer = null;
        name.TextChanged += (_, _) =>
        {
            Note();
            timer ??= name.DispatcherQueue.CreateTimer();
            timer.Interval = debounce;
            timer.Stop();
            timer.Tick -= Commit;
            timer.Tick += Commit;
            timer.Start();
        };
        void Commit(DispatcherQueueTimer t, object? _)
        {
            t.Stop();
            service.SetProfile(name.Text, service.Profile.Colour);
        }
        context.Shown += () => name.DispatcherQueue.TryEnqueue(() => { if (!name.FocusState.HasFlag(FocusState.Keyboard)) name.Text = service.Profile.Name ?? ""; });
        panel.Children.Add(name);
        panel.Children.Add(note);

        panel.Children.Add(new TextBlock { Text = "Colour", Margin = new Thickness(0, 8, 0, 0) });
        // the nine choices wrap onto as many rows as the page's width needs (a row of them ran off the edge)
        var colours = new ItemsRepeater { Layout = new UniformGridLayout { MinItemWidth = 104, MinItemHeight = 32, MinColumnSpacing = 4, MinRowSpacing = 2 } };
        var choices = new List<UIElement>();
        var group = "superdrop.colour";
        foreach (var hue in new string?[] { null }.Concat(Hues))
        {
            var label = hue is null ? "Automatic" : SuperDropLook.ColourWord(hue);
            var radio = new RadioButton { Content = label, GroupName = group, IsChecked = service.Profile.Colour == hue, MinWidth = 0, Padding = new Thickness(6, 0, 6, 0) };
            AutomationProperties.SetAutomationId(radio, "settings.superdrop.colour:" + (hue ?? "automatic"));
            AutomationProperties.SetName(radio, label);
            var chosen = hue;
            radio.Click += (_, _) => service.SetProfile(name.Text, chosen);
            choices.Add(radio);
        }
        colours.ItemsSource = choices;
        AutomationProperties.SetAutomationId(colours, "settings.superdrop.colours");
        panel.Children.Add(colours);
        return panel;
    }

    // ---- where received files go

    private static async Task<string?> AskFolderAsync(SettingsContext context)
    {
        if (context.Services.Environment.IsE2E)
        {
            var file = Path.Combine(context.Services.Environment.UserData, "e2e-superdrop-receive-pick.json");
            try
            {
                if (!File.Exists(file)) return null;
                using var document = JsonDocument.Parse(await File.ReadAllTextAsync(file));
                return document.RootElement.TryGetProperty("path", out var p) ? p.GetString() : null;
            }
            catch (Exception e) when (e is IOException or JsonException) { return null; }
        }
        var picker = new Windows.Storage.Pickers.FolderPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.Downloads };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, SettingsWindowHost.Handle);
        return (await picker.PickSingleFolderAsync())?.Path;
    }

    private static FrameworkElement Receive(SettingsContext context)
    {
        var service = SuperDropService.For(context.Services);
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(Heading("Save received files to"));
        var resolution = service.ReceiveResolution;
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var current = new TextBlock { Text = resolution.Folder, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 380 };
        AutomationProperties.SetAutomationId(current, "settings.superdrop.receive-folder");
        ToolTipService.SetToolTip(current, resolution.Folder);
        row.Children.Add(current);
        var choose = new Button { Content = "Choose folder…" };
        AutomationProperties.SetAutomationId(choose, "settings.superdrop.receive-choose");
        choose.Click += async (_, _) =>
        {
            if (await AskFolderAsync(context) is { Length: > 0 } path) service.SetReceiveFolder(path);
        };
        row.Children.Add(choose);
        if (service.ReceiveStore.Choice().Path is not null)
        {
            var reset = new Button { Content = "Use Downloads" };
            AutomationProperties.SetAutomationId(reset, "settings.superdrop.receive-downloads");
            reset.Click += (_, _) => service.SetReceiveFolder(null);
            row.Children.Add(reset);
        }
        panel.Children.Add(row);
        if (service.ReceiveNotice is { } notice) panel.Children.Add(Caption(notice, "settings.superdrop.receive-notice"));
        return panel;
    }

    // ---- trusted and blocked computers

    private static FrameworkElement Trust(SettingsContext context)
    {
        var service = SuperDropService.For(context.Services);
        var book = service.Trust.Book();
        var panel = new StackPanel { Spacing = 8 };
        panel.Children.Add(Heading("Trusted computers"));
        if (book.Trusted.Count == 0) panel.Children.Add(Caption("No computer is trusted.", "settings.superdrop.trusted-none"));
        foreach (var entry in book.Trusted)
        {
            var row = new Grid { ColumnSpacing = 12 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var text = new StackPanel { Spacing = 2 };
            var title = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            title.Children.Add(new TextBlock { Text = entry.Name, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] });
            title.Children.Add(new FontIcon { Glyph = "\uE930", FontSize = 14, Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["SystemFillColorSuccessBrush"] });
            text.Children.Add(title);
            text.Children.Add(Caption($"{entry.Id.Short} · since {entry.Since.LocalDateTime:d}", "settings.superdrop.trusted-since:" + entry.Id.Text));
            var accept = new CheckBox { Content = "Accept without asking", IsChecked = entry.AcceptWithoutAsking, MinWidth = 0 };
            AutomationProperties.SetAutomationId(accept, "settings.superdrop.accept-without-asking:" + entry.Id.Text);
            var id = entry.Id;
            accept.Click += (_, _) => service.SetAcceptWithoutAsking(id, accept.IsChecked == true);
            text.Children.Add(accept);
            AutomationProperties.SetAutomationId(title, "settings.superdrop.trusted:" + entry.Id.Text);
            AutomationProperties.SetName(title, entry.Name);
            row.Children.Add(text);
            var stop = new Button { Content = "Stop trusting", VerticalAlignment = VerticalAlignment.Top };
            AutomationProperties.SetAutomationId(stop, "settings.superdrop.stop-trusting:" + entry.Id.Text);
            AutomationProperties.SetName(stop, "Stop trusting " + entry.Name);
            stop.Click += (_, _) => service.StopTrusting(id);
            Grid.SetColumn(stop, 1);
            row.Children.Add(stop);
            panel.Children.Add(row);
        }
        var blocked = Heading("Blocked computers");
        blocked.Margin = new Thickness(0, 12, 0, 0);
        panel.Children.Add(blocked);
        if (book.Blocked.Count == 0) panel.Children.Add(Caption("No computer is blocked.", "settings.superdrop.blocked-none"));
        foreach (var entry in book.Blocked)
        {
            var row = new Grid { ColumnSpacing = 12 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var text = new StackPanel { Spacing = 2 };
            var title = new TextBlock { Text = entry.Name, Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"] };
            AutomationProperties.SetAutomationId(title, "settings.superdrop.blocked:" + entry.Id.Text);
            text.Children.Add(title);
            text.Children.Add(Caption($"{entry.Id.Short} · since {entry.Since.LocalDateTime:d}", "settings.superdrop.blocked-since:" + entry.Id.Text));
            row.Children.Add(text);
            var unblock = new Button { Content = "Unblock", VerticalAlignment = VerticalAlignment.Top };
            AutomationProperties.SetAutomationId(unblock, "settings.superdrop.unblock:" + entry.Id.Text);
            AutomationProperties.SetName(unblock, "Unblock " + entry.Name);
            var id = entry.Id;
            unblock.Click += (_, _) => service.Unblock(id);
            Grid.SetColumn(unblock, 1);
            row.Children.Add(unblock);
            panel.Children.Add(row);
        }
        return panel;
    }
}
