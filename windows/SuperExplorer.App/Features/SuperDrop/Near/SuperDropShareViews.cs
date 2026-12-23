using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>The cards of the Wi-Fi share (§21): the sharer's sheet, the code both people compare, the joiner's question, and the ending's one sentence.</summary>
public static class SuperDropShareFeature
{
    public static void Register(AppRegistry app)
    {
        SuperDropSeams.TopCards.Add(new SuperDropCardContribution("superdrop.share", 20, window => SuperDropShareViews.Cards(window)));
        SuperDropSeams.NodeMenu.Add(new SuperDropMenuContribution("superdrop.share-wifi", 30, "Share Wi-Fi…", (window, peer) =>
        {
            SuperDropShareCenter.For(window.Services).OpenSheet(peer);
            return Task.CompletedTask;
        })
        { When = peer => peer.Trusted && peer.AnotherNetwork });
        SuperDropSeams.NodeBelow.Add(new SuperDropNodeContribution("superdrop.share-wifi", 30, context =>
        {
            var center = SuperDropShareCenter.For(context.Window.Services);
            if (!center.CanShare(context.Peer)) return null;
            var button = new Button { Content = "Share Wi-Fi…", HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 4, 0, 0) };
            AutomationProperties.SetAutomationId(button, "superdrop.share-wifi:" + context.Peer.Id.Text);
            AutomationProperties.SetName(button, "Share Wi-Fi with " + context.Peer.Name);
            button.Click += (_, _) => center.OpenSheet(context.Peer);
            return button;
        }));
        app.Commands.Add(new Command("superdrop.share-wifi", 652, "Share Wi-Fi…", c =>
        {
            var service = SuperDropService.For(c.Window.Services);
            if (service.Selected is { } id && service.Peer(id) is { } peer) SuperDropShareCenter.For(c.Window.Services).OpenSheet(peer);
            return Task.CompletedTask;
        })
        {
            When = c => c.Pane.IsSuperDrop && SuperDropService.For(c.Window.Services).Selected is { } id && SuperDropService.For(c.Window.Services).Peer(id) is { } p && SuperDropShareCenter.For(c.Window.Services).CanShare(p),
            Menu = new MenuPlacement("File", 46), MenuHidden = c => !c.Pane.IsSuperDrop,
        });
        app.TestCommands.Add(new TestCommandContribution("superdrop.e2e-share-corrupt-nonce", 96, (window, _) =>
        {
            SuperDropShareCenter.For(window.Services).CorruptNextNonce();
            return Task.FromResult<object?>("done");
        }));
    }
}

internal static class SuperDropShareViews
{
    public static FrameworkElement? Cards(WindowContext window)
    {
        var center = SuperDropShareCenter.For(window.Services);
        var stack = new StackPanel { Spacing = 8 };
        if (center.Sheet is { } sheet) stack.Children.Add(Sheet(center, sheet));
        foreach (var session in center.Sessions.Where(s => !s.Dismissed).ToList())
            if (session.Role == SuperDropShareMachine.Roles.Joiner && !session.Established && session.Outcome is null) continue;   // nothing is shown before the handshake proved a trusted ID
            else stack.Children.Add(Card(session));
        return stack.Children.Count == 0 ? null : stack;
    }

    private static Border Frame(FrameworkElement content)
    {
        var border = new Border { Padding = new Thickness(16), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Child = content, MaxWidth = 560, HorizontalAlignment = HorizontalAlignment.Center };
        border.Loaded += (_, _) =>
        {
            border.Background = SuperDropLook.Brush(border, "CardBackgroundFillColorDefaultBrush");
            border.BorderBrush = SuperDropLook.Brush(border, "CardStrokeColorDefaultBrush");
        };
        return border;
    }

    private static TextBlock Line(string text, string id, bool secondary = false, bool bold = false)
    {
        var block = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, FontWeight = bold ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal, Opacity = secondary ? 0.72 : 1 };
        AutomationProperties.SetAutomationId(block, id);
        return block;
    }

    private static Button Action(string text, string id, Action run, bool accent = false)
    {
        var button = new Button { Content = text, MinWidth = 96 };
        if (accent) button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        AutomationProperties.SetAutomationId(button, id);
        AutomationProperties.SetName(button, text);
        button.Click += (_, _) => run();
        return button;
    }

    // ---- the card of one share

    private static FrameworkElement Card(SuperDropShareSession s)
    {
        var panel = new StackPanel { Spacing = 8 };
        var name = s.PeerName;
        var title = s.Role == SuperDropShareMachine.Roles.Sharer
            ? (s.Outcome is null ? $"Sharing the Wi-Fi “{s.Ssid}” with {name}" : $"Wi-Fi “{s.Ssid}” and {name}")
            : (s.Offer is null ? $"{name} wants to share a Wi-Fi" : SuperDropShareText.JoinTitle(name, s.Ssid));
        panel.Children.Add(Line(title, "superdrop.share.map.title", bold: true));
        if (s.Role == SuperDropShareMachine.Roles.Joiner && s.Offer is { } offer && s.Outcome is null) panel.Children.Add(Line(offer.Security == SuperDropWifiSecurity.Open ? SuperDropShareText.OpenNote : "The password comes sealed, only after you both agree.", "superdrop.share.map.note", secondary: true));
        if (s.Outcome is not null)
        {
            panel.Children.Add(Line(s.Message, "superdrop.share.map.message"));
            panel.Children.Add(Action("OK", "superdrop.share.map.dismiss", s.Dismiss));
        }
        else if (s.LocationPending)
        {
            panel.Children.Add(Line(SuperDropShareText.JoinerLocationSentence, "superdrop.share.map.location"));
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            row.Children.Add(Action("Continue", "superdrop.share.map.location-continue", () => _ = s.ContinueAfterLocationReasonAsync(), accent: true));
            row.Children.Add(Action("Not now", "superdrop.share.map.not-now", () => s.Press(false)));
            panel.Children.Add(row);
        }
        else if (s.Code is { } code)
        {
            panel.Children.Add(Line(SuperDropShareText.CodeLine(code), "superdrop.share.map.code", bold: true));
            if (s.NeedsPress)
            {
                panel.Children.Add(Line($"Check that {name} shows the same code.", "superdrop.share.map.check", secondary: true));
                var joiner = s.Role == SuperDropShareMachine.Roles.Joiner;
                var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                row.Children.Add(Action(joiner ? "Join" : "They match", joiner ? "superdrop.share.map.join" : "superdrop.share.map.match", () => s.Press(true), accent: true));
                row.Children.Add(Action(joiner ? "Not now" : "They don’t match", joiner ? "superdrop.share.map.not-now" : "superdrop.share.map.no-match", () => s.Press(false)));
                panel.Children.Add(row);
            }
            else if (s.WaitsForThem) panel.Children.Add(Line(SuperDropShareText.WaitingForThem(name), "superdrop.share.map.waiting", secondary: true));
            else panel.Children.Add(Line(s.SecretArrived || s.PasswordSent ? "Working on it…" : "Waiting…", "superdrop.share.map.working", secondary: true));
            if (s.Role == SuperDropShareMachine.Roles.Sharer && s.Phase == SuperDropShareMachine.Phases.Pairing) panel.Children.Add(Action("Cancel", "superdrop.share.map.cancel", s.Cancel));
        }
        else
        {
            panel.Children.Add(Line(s.Role == SuperDropShareMachine.Roles.Sharer ? $"Opening a Bluetooth connection to {name}…" : "Connecting…", "superdrop.share.map.working", secondary: true));
            if (s.Role == SuperDropShareMachine.Roles.Sharer) panel.Children.Add(Action("Cancel", "superdrop.share.map.cancel", s.Cancel));
        }
        return Frame(panel);
    }

    // ---- the sharer's sheet

    private static FrameworkElement Sheet(SuperDropShareCenter center, ShareSheetState sheet)
    {
        // the map draws its cards again whenever anything changes: the typed fields must survive that, so the same element is handed back (its problem line is updated in place)
        var signature = $"{sheet.NeedsLocationReason}|{sheet.Refusal}|{sheet.Kind}";
        if (sheet.View is FrameworkElement kept && sheet.Signature == signature)
        {
            if (kept.Parent is Panel old) old.Children.Remove(kept);
            if (sheet.ProblemBlock is { } block) { block.Text = sheet.Problem ?? ""; block.Visibility = sheet.Problem is null ? Visibility.Collapsed : Visibility.Visible; }
            return kept;
        }
        var made = BuildSheet(center, sheet);
        sheet.View = made;
        sheet.Signature = signature;
        return made;
    }

    private static FrameworkElement BuildSheet(SuperDropShareCenter center, ShareSheetState sheet)
    {
        var panel = new StackPanel { Spacing = 8 };
        panel.Children.Add(Line($"Share Wi-Fi with {sheet.Peer.Name}", "superdrop.share.sheet.title", bold: true));
        var cancel = Action("Cancel", "superdrop.share.sheet.cancel", center.CancelSheet);

        if (sheet.NeedsLocationReason)
        {
            panel.Children.Add(Line(SuperDropShareText.LocationSentence, "superdrop.share.sheet.location"));
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            row.Children.Add(Action("Continue", "superdrop.share.sheet.continue", () => _ = center.ContinueSheetAsync(), accent: true));
            row.Children.Add(cancel);
            panel.Children.Add(row);
            return Frame(panel);
        }
        if (sheet.Refusal is { } refusal)
        {
            panel.Children.Add(Line(refusal, "superdrop.share.sheet.refused"));
            panel.Children.Add(cancel);
            return Frame(panel);
        }

        var ssid = new TextBox { Header = "Wi-Fi name", Text = sheet.Ssid, MaxLength = 32 };
        AutomationProperties.SetAutomationId(ssid, "superdrop.share.sheet.ssid");
        AutomationProperties.SetName(ssid, "Wi-Fi name");
        panel.Children.Add(ssid);

        var security = new ComboBox { Header = "Security", ItemsSource = new[] { "Password", "No password" }, SelectedIndex = SuperDropShareRules.PlanFor(sheet.Kind) is SuperDropShareRules.Plan.Share { Security: SuperDropWifiSecurity.Open } ? 1 : 0, MinWidth = 180 };
        AutomationProperties.SetAutomationId(security, "superdrop.share.sheet.security");
        AutomationProperties.SetName(security, "Security");
        if (SuperDropShareRules.PlanFor(sheet.Kind) is SuperDropShareRules.Plan.Choose) panel.Children.Add(security);

        var password = new PasswordBox { Header = "Wi-Fi password", MaxLength = 64 };
        AutomationProperties.SetAutomationId(password, "superdrop.share.sheet.password");
        AutomationProperties.SetName(password, "Wi-Fi password");
        var open = sheet.Kind == SuperDropWifiKind.Open || (SuperDropShareRules.PlanFor(sheet.Kind) is SuperDropShareRules.Plan.Choose && security.SelectedIndex == 1);
        if (open) panel.Children.Add(Line(SuperDropShareText.OpenNote, "superdrop.share.sheet.open-note", secondary: true));
        else panel.Children.Add(password);

        var portal = new CheckBox { Content = "This Wi-Fi shows a login page (a hotel, an airport)" };
        AutomationProperties.SetAutomationId(portal, "superdrop.share.sheet.portal");
        AutomationProperties.SetName(portal, "This Wi-Fi shows a login page");
        panel.Children.Add(portal);

        var remember = new CheckBox { Content = "Remember in Credential Manager", IsChecked = false };
        AutomationProperties.SetAutomationId(remember, "superdrop.share.sheet.remember");
        AutomationProperties.SetName(remember, "Remember in Credential Manager");
        if (!open && center.Remember().Available) panel.Children.Add(remember);

        panel.Children.Add(Line(SuperDropShareText.KeepWarning(sheet.Peer.Name), "superdrop.share.sheet.keep", secondary: true));
        var problemBlock = Line(sheet.Problem ?? "", "superdrop.share.sheet.problem");
        problemBlock.Visibility = sheet.Problem is null ? Visibility.Collapsed : Visibility.Visible;
        sheet.ProblemBlock = problemBlock;
        panel.Children.Add(problemBlock);

        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        buttons.Children.Add(Action("Share", "superdrop.share.sheet.share", () =>
        {
            var wifi = open ? SuperDropWifiSecurity.Open : SuperDropWifiSecurity.Personal;
            var typed = password.Password;
            password.Password = "";
            sheet.Problem = null;
            _ = center.ShareAsync(ssid.Text.Trim(), typed, wifi, portal.IsChecked == true, remember.IsChecked == true);
        }, accent: true));
        buttons.Children.Add(cancel);
        panel.Children.Add(buttons);
        return Frame(panel);
    }
}
