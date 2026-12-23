using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// "Don't see a computer?" (§19): the checklist in its fixed order with one sentence and at most one fix each, and "Connect by address…". The facts are read only while
/// the panel is open, off the UI thread, by the platform lane's read-only probes; under e2e they come from <c>&lt;userData&gt;\e2e-superdrop-facts.json</c>.
/// </summary>
public sealed class SuperDropWhy
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<AppServices, SuperDropWhy> all = [];
    public static SuperDropWhy For(AppServices services) => all.GetValue(services, s => new SuperDropWhy(s));

    private readonly AppServices services;
    private readonly DateTime started = DateTime.UtcNow;
    private IReadOnlyList<SuperDropCheck> checks = [];
    private string signature = "";
    private bool reading;

    private SuperDropWhy(AppServices services) => this.services = services;

    public bool Open { get; private set; }
    public IReadOnlyList<SuperDropCheck> Checks => checks;
    public List<string> FixesRun { get; } = [];
    /// <summary>A fix is recorded, never opened, under e2e.</summary>
    public int Reads { get; private set; }

    private SuperDropService Service => SuperDropService.For(services);
    private SuperDropExchanges Exchanges => SuperDropExchanges.For(services);

    public void Toggle(bool? open = null)
    {
        Open = open ?? !Open;
        if (Open) _ = ReadAsync();
        else checks = [];
        SuperDropSeams.Refresh();
    }

    private async Task ReadAsync()
    {
        if (reading) return;
        reading = true;
        try
        {
            var env = services.Environment;
            var e2e = env.IsE2E;
            var userData = env.UserData;
            var facts = await Task.Run(() => Facts(e2e, userData));
            Reads++;
            var done = SuperDropDiagnosis.Checks(Complete(facts));
            var now = string.Join("|", done.Select(c => $"{c.Id}:{c.Status}:{c.Sentence}"));
            checks = done;
            if (now != signature) { signature = now; SuperDropSeams.Refresh(); }
        }
        finally { reading = false; }
    }

    /// <summary>Asked again by a tick of the map while the panel is open.</summary>
    public void Refresh() { if (Open) _ = ReadAsync(); }

    private SuperDropDiagnosisFacts Complete(SuperDropDiagnosisFacts read)
    {
        var service = Service;
        var peers = service.Peers;
        return read with
        {
            Running = Exchanges.Engine is not null ? SuperDropFact.Yes : SuperDropFact.No,
            NotRunningReason = Exchanges.Engine is not null ? null : "Super Drop is not listening yet.",
            Visibility = service.Visibility,
            ComputersOnMap = peers.Count(p => !p.Offline),
            SawComputer = peers.Count > 0 || service.Changes > 0 && peers.Count > 0,
            SecondsLooking = (DateTime.UtcNow - started).TotalSeconds,
            Unreachable = Exchanges.Unreachable.ToList(),
            Incompatible = peers.Where(p => p.Incompatible is not null).Select(p => new SuperDropIncompatibleComputer(p.Name, p.Incompatible!)).ToList(),
        };
    }

    private static SuperDropDiagnosisFacts Facts(bool e2e, string userData)
    {
        if (e2e)
        {
            var file = Path.Combine(userData, "e2e-superdrop-facts.json");
            if (!File.Exists(file)) return new SuperDropDiagnosisFacts();
            try
            {
                using var doc = System.Text.Json.JsonDocument.Parse(File.ReadAllText(file));
                SuperDropFact Get(string key, SuperDropFact fallback) =>
                    doc.RootElement.TryGetProperty(key, out var v) && v.ValueKind is System.Text.Json.JsonValueKind.True or System.Text.Json.JsonValueKind.False
                        ? v.GetBoolean() ? SuperDropFact.Yes : SuperDropFact.No
                        : doc.RootElement.TryGetProperty(key, out var u) && u.ValueKind == System.Text.Json.JsonValueKind.String && u.GetString() == "unknown" ? SuperDropFact.Unknown : fallback;
                return new SuperDropDiagnosisFacts
                {
                    FirewallBlocks = Get("firewallBlocks", SuperDropFact.No),
                    FirewallRuleBlocks = Get("firewallRuleBlocks", SuperDropFact.No),
                    PublicNetwork = Get("publicNetwork", SuperDropFact.No),
                    OnNetwork = Get("onNetwork", SuperDropFact.Yes),
                    VpnOn = Get("vpn", SuperDropFact.No),
                };
            }
            catch (Exception) { return new SuperDropDiagnosisFacts(); }
        }
        SuperDropFact Of(bool? value) => value is null ? SuperDropFact.Unknown : value.Value ? SuperDropFact.Yes : SuperDropFact.No;
        var firewall = SuperDropProbes.ReadFirewall(Environment.ProcessPath);
        var networks = SuperDropProbes.ReadNetworks();
        return new SuperDropDiagnosisFacts
        {
            FirewallBlocks = Of(firewall.Enabled is true ? firewall.BlocksAllInbound : firewall.Enabled is false ? false : null),
            FirewallRuleBlocks = Of(firewall.BlockRuleForProgram),
            PublicNetwork = networks.Count == 0 ? SuperDropFact.Unknown : networks.Any(n => n.Category == SuperDropNetworkCategory.Public) ? SuperDropFact.Yes : SuperDropFact.No,
            OnNetwork = networks.Count > 0 ? SuperDropFact.Yes : SuperDropFact.No,
            VpnOn = Of(SuperDropProbes.VpnActive()),
        };
    }

    // ---- the fixes: fixed addresses only (never built from data); recorded, not opened, under e2e

    public async Task RunFixAsync(WindowContext window, SuperDropFix fix)
    {
        FixesRun.Add(fix.ToString());
        if (services.Environment.IsE2E) { SuperDropSeams.Refresh(); return; }
        switch (fix)
        {
            case SuperDropFix.OpenFirewallSettings: Launch("windowsdefender://network"); break;
            case SuperDropFix.OpenNetworkSettings: Launch("ms-settings:network"); break;
            case SuperDropFix.OpenPrivacySettings: Launch("ms-settings:privacy"); break;
            case SuperDropFix.ChangeVisibility: await window.RunAsync("app.settings"); break;
            case SuperDropFix.ConnectByAddress: await SuperDropConnectUi.AskAsync(window); break;
            case SuperDropFix.CheckForUpdates: if (window.Registry.Commands["updates.check"] is not null) await window.RunAsync("updates.check"); break;
        }
    }

    private static void Launch(string address)
    {
        try { Process.Start(new ProcessStartInfo(address) { UseShellExecute = true }); } catch (Exception) { /* nothing to open: the sentence stays */ }
    }

    // ---- the cards

    private sealed record Holder(string Key, FrameworkElement Element);
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<WindowContext, Holder> panels = [];
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<WindowContext, Holder> links = [];

    /// <summary>The link under the map: "Don't see a computer?" and "Connect by address…".</summary>
    public static FrameworkElement? Link(WindowContext window)
    {
        var why = SuperDropWhy.For(window.Services);
        if (why.Open) return null; // the checklist is open: its own card says it
        if (links.TryGetValue(window, out var have)) return have.Element;
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16, HorizontalAlignment = HorizontalAlignment.Center };
        var link = new HyperlinkButton { Content = "Don’t see a computer?", FontSize = 12 };
        AutomationProperties.SetAutomationId(link, "superdrop.why");
        link.Click += (_, _) => why.Toggle();
        var connect = new HyperlinkButton { Content = "Connect by address…", FontSize = 12 };
        AutomationProperties.SetAutomationId(connect, "superdrop.connect-link");
        connect.Click += async (_, _) => await SuperDropConnectUi.AskAsync(window);
        row.Children.Add(link);
        row.Children.Add(connect);
        links.Add(window, new Holder("", row));
        return row;
    }

    /// <summary>The checklist: one line per check, a fix button where one helps.</summary>
    public static FrameworkElement? Panel(WindowContext window)
    {
        var why = SuperDropWhy.For(window.Services);
        if (!why.Open) return null;
        var key = string.Join("|", why.checks.Select(c => $"{c.Id}:{c.Status}:{c.Sentence}"));
        if (panels.TryGetValue(window, out var have) && have.Key == key) return have.Element;
        var computer = "PC";
        var card = new StackPanel { Spacing = 6 };
        var frame = new Border
        {
            Child = card, Padding = new Thickness(18, 14, 18, 14), CornerRadius = new CornerRadius(8), MaxWidth = 560, HorizontalAlignment = HorizontalAlignment.Center,
            Background = SuperDropLook.Brush(window.Root!, "CardBackgroundFillColorDefaultBrush"),
            BorderBrush = SuperDropLook.Brush(window.Root!, "CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1),
        };
        AutomationProperties.SetAutomationId(frame, "superdrop.why.panel");
        var title = new TextBlock { Text = "Don’t see a computer?", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
        card.Children.Add(title);
        if (why.checks.Count == 0) card.Children.Add(new TextBlock { Text = "Looking…" });
        foreach (var check in why.checks)
        {
            var line = new Grid { ColumnSpacing = 8 };
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var glyph = SuperDropLook.Glyph(window.Root!, check.Status switch { SuperDropCheckStatus.Ok => "\uE73E", SuperDropCheckStatus.Problem => "\uE7BA", _ => "\uE9CE" }, 14,
                check.Status == SuperDropCheckStatus.Problem ? "SystemFillColorCriticalBrush" : "TextFillColorSecondaryBrush");
            var text = new TextBlock { Text = check.Sentence, TextWrapping = TextWrapping.Wrap };
            AutomationProperties.SetAutomationId(text, "superdrop.why.line:" + check.Id.ToString().ToLowerInvariant());
            AutomationProperties.SetName(text, $"{check.Id.Name(computer)}: {check.Sentence}");
            Grid.SetColumn(text, 1);
            line.Children.Add(glyph);
            line.Children.Add(text);
            if (check.Fix is { } fix)
            {
                var button = new Button { Content = fix.Title(computer) };
                AutomationProperties.SetAutomationId(button, "superdrop.why.fix:" + check.Id.ToString().ToLowerInvariant());
                button.Click += async (_, _) => await why.RunFixAsync(window, fix);
                Grid.SetColumn(button, 2);
                line.Children.Add(button);
            }
            card.Children.Add(line);
        }
        var close = new Button { Content = "Close", HorizontalAlignment = HorizontalAlignment.Right };
        AutomationProperties.SetAutomationId(close, "superdrop.why.close");
        close.Click += (_, _) => why.Toggle(false);
        card.Children.Add(close);
        panels.Remove(window);
        panels.Add(window, new Holder(key, frame));
        return frame;
    }

    public object State => new
    {
        open = Open, reads = Reads, fixes = FixesRun,
        checks = checks.Select(c => new { id = c.Id.ToString().ToLowerInvariant(), status = c.Status.ToString().ToLowerInvariant(), sentence = c.Sentence, fix = c.Fix?.ToString(), details = c.Details }).ToList(),
    };
}

/// <summary>"Connect by address…" (§19.4): a sentence and a field; the answer is the computer on the map or the reason in words.</summary>
public static class SuperDropConnectUi
{
    public static async Task AskAsync(WindowContext window)
    {
        if (window.Root?.XamlRoot is not { } xamlRoot) return;
        var exchanges = SuperDropExchanges.For(window.Services);
        var field = new TextBox { PlaceholderText = "192.168.1.20 or office.local", MinWidth = 320 };
        AutomationProperties.SetAutomationId(field, "superdrop.connect.field");
        AutomationProperties.SetName(field, "Address of the other computer");
        var message = new TextBlock { TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
        AutomationProperties.SetAutomationId(message, "superdrop.connect.message");
        var body = new StackPanel { Spacing = 8, Children = { new TextBlock { Text = "Type the address of the other computer. Its Super Drop must be open there.", TextWrapping = TextWrapping.Wrap }, field, message } };
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root.ActualTheme, Title = "Connect by address", Content = body,
            PrimaryButtonText = "Connect", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary,
        };
        AutomationProperties.SetAutomationId(dialog, "superdrop.connect.sheet");
        dialog.Loaded += (_, _) =>
        {
            if (dialog.FindName("PrimaryButton") is Button primary) AutomationProperties.SetAutomationId(primary, "superdrop.connect.confirm");
            if (dialog.FindName("CloseButton") is Button close) AutomationProperties.SetAutomationId(close, "superdrop.connect.cancel");
        };
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            args.Cancel = true;
            dialog.IsPrimaryButtonEnabled = false;
            var sentence = await exchanges.ConnectAsync(field.Text);
            dialog.IsPrimaryButtonEnabled = true;
            if (sentence is null) { dialog.Hide(); return; }
            message.Text = sentence;
            message.Visibility = Visibility.Visible;
        };
        await dialog.ShowAsync();
    }
}
