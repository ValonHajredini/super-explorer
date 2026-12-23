using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

public enum SuperDropCardStyle { Map, Popover }

/// <summary>
/// The question a computer's offer asks (§9.5), one control in two places: the top of the map and the transfers flyout. Made from the transfer
/// object, drawn again whenever it (or its pairing) changes. Accept / Decline go through <see cref="SuperDropExchanges.Answer"/>: the first answer counts.
/// </summary>
public sealed class SuperDropQuestionCard : ContentControl
{
    private readonly SuperDropExchanges exchanges;
    private readonly SuperDropIncoming incoming;
    private readonly SuperDropCardStyle style;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private Action<SuperDropTransferBase>? onChanged;
    private Action<SuperDropPairingInfo>? onPairing;
    private SuperDropPairingInfo? subscribedPairing;

    public SuperDropQuestionCard(SuperDropExchanges exchanges, SuperDropIncoming incoming, SuperDropCardStyle style)
    {
        (this.exchanges, this.incoming, this.style) = (exchanges, incoming, style);
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        Loaded += (_, _) =>
        {
            Loads++;
            if (onChanged is null)
            {
                onChanged = _ => queue.TryEnqueue(Rebuild);
                incoming.Changed += onChanged;
            }
            Rebuild();
        };
        Unloaded += (_, _) =>
        {
            if (onChanged is not null) incoming.Changed -= onChanged;
            onChanged = null;
            if (subscribedPairing is not null && onPairing is not null) subscribedPairing.Changed -= onPairing;
            subscribedPairing = null;
        };
    }

    public static int Loads { get; private set; }
    public static int Rebuilds { get; private set; }

    private string Part => style == SuperDropCardStyle.Map ? "map" : "popover";
    private string Id(string name) => $"superdrop.question.{Part}.{name}";

    private void Rebuild()
    {
        Rebuilds++;
        if (incoming.Pairing is { } pairing && !ReferenceEquals(pairing, subscribedPairing))
        {
            if (subscribedPairing is not null && onPairing is not null) subscribedPairing.Changed -= onPairing;
            subscribedPairing = pairing;
            onPairing = _ => queue.TryEnqueue(Rebuild);
            pairing.Changed += onPairing;
        }
        Content = Build();
    }

    private FrameworkElement Build()
    {
        var peer = SuperDropExchanges.Plain(incoming.Peer.Name);
        var offer = incoming.Offer;
        var column = new StackPanel { Spacing = 8 };
        // who asks
        var head = new Grid { ColumnSpacing = 12 };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var hue = SuperDropService.For(exchanges.Services).Peer(incoming.Peer.Id)?.Hello.Colour;
        head.Children.Add(SuperDropLook.Identicon(this, new SuperDropIdenticon(incoming.Peer.Id, hue), 6));
        var heading = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var title = Text(offer is null ? $"“{peer}” wants to send you files" : SuperDropOfferText.Question(peer, offer), "BodyStrongTextBlockStyle", "TextFillColorPrimaryBrush", Id("title"));
        heading.Children.Add(title);
        heading.Children.Add(Text($"{SuperDropQuestionWords.System(incoming.Peer.Os)} · {incoming.Peer.Id.Short}", "CaptionTextBlockStyle", "TextFillColorSecondaryBrush", Id("detail")));
        Grid.SetColumn(heading, 1);
        head.Children.Add(heading);
        column.Children.Add(head);

        // the code (§14.3): its own quiet block above what is asked, so it is clear which pair answers what
        var pairing = incoming.Pairing;
        if (pairing is { Code: { } code } && !incoming.PeerTrusted)
        {
            var quiet = new StackPanel { Spacing = 4 };
            quiet.Children.Add(Text($"Is it really {peer}?", "CaptionTextBlockStyle", "TextFillColorSecondaryBrush"));
            quiet.Children.Add(Text(pairing.Result is null ? SuperDropTrustText.CodeLine(code, peer) : "Code " + code, "BodyTextBlockStyle", "TextFillColorPrimaryBrush", Id("code")));
            if (pairing.Result is { } result)
                quiet.Children.Add(Text(PairingWords.Result(result, peer), "CaptionTextBlockStyle", result.Kind == SuperDropPairingResultKind.Trusted ? "SystemFillColorSuccessBrush" : "SystemFillColorCautionBrush", Id("pair-message")));
            else if (pairing.NeedsPress)
            {
                var presses = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                var no = Button("They don’t match", Id("no-match"), () => exchanges.Engine?.PairingPress(pairing.Id, false));
                var yes = Button("They match", Id("match"), () => exchanges.Engine?.PairingPress(pairing.Id, true));
                foreach (var small in new[] { no, yes }) { small.FontSize = 12; small.Padding = new Thickness(8, 2, 8, 2); small.MinHeight = 26; presses.Children.Add(small); }
                quiet.Children.Add(presses);
            }
            else if (pairing.MyPress == true) quiet.Children.Add(Text(SuperDropTrustText.WaitingForThem(peer), "CaptionTextBlockStyle", "TextFillColorSecondaryBrush", Id("waiting")));
            column.Children.Add(quiet);
            column.Children.Add(new Border { Height = 1, Background = SuperDropLook.Brush(this, "DividerStrokeColorDefaultBrush"), Margin = new Thickness(0, 2, 0, 2) });
        }

        // what
        if (offer is not null) column.Children.Add(Items(offer));
        if (incoming.Offer is { } o && !incoming.HasRoom)
            column.Children.Add(Text(incoming.TooLargeLimit is { } max
                ? SuperDropWireOutcomeText.ForReceiver(SuperDropWireOutcome.TooLarge(max), "")
                : $"There isn’t enough space on this PC for {SuperDropSizeText.Format(o.Size)}.", "CaptionTextBlockStyle", "SystemFillColorCriticalBrush", Id("room")));
        if (incoming.NamesChanged is { Count: > 0 } names)
            column.Children.Add(Text(SuperDropExchanges.NamesSentence(names.Count, true, peer).Replace("were changed", "will be changed").Replace("was changed", "will be changed"),
                "CaptionTextBlockStyle", "TextFillColorSecondaryBrush", Id("names")));
        if (SuperDropOfferText.Links(incoming.Links) is { } links) column.Children.Add(Text(links, "CaptionTextBlockStyle", "TextFillColorSecondaryBrush", Id("links")));
        var view = SuperDropService.For(exchanges.Services).Peer(incoming.Peer.Id);
        if (incoming.PeerTrusted)
        {
            var trusted = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            trusted.Children.Add(SuperDropLook.TrustedMark(this));
            trusted.Children.Add(Text("A computer you trust", "CaptionTextBlockStyle", "TextFillColorSecondaryBrush", Id("trusted")));
            column.Children.Add(trusted);
        }
        if (view?.LookalikeOf is { } twin)
            column.Children.Add(Text(SuperDropTrustText.LookalikeWarning(twin), "CaptionTextBlockStyle", "SystemFillColorCautionBrush", Id("lookalike")));

        // Block · Decline · Accept
        var buttons = new Grid { Margin = new Thickness(0, 4, 0, 0) };
        buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        if (!incoming.PeerTrusted)
        {
            var block = new HyperlinkButton { Content = "Block", FontSize = 12, Padding = new Thickness(2, 2, 2, 2), VerticalAlignment = VerticalAlignment.Center }; // a quiet text button, away from the answer
            AutomationProperties.SetAutomationId(block, Id("block"));
            AutomationProperties.SetName(block, "Block");
            block.Click += (_, _) => { exchanges.Answer(incoming, SuperDropAnswer.Decline, Route); SuperDropService.For(exchanges.Services).Block(incoming.Peer.Id); };
            block.HorizontalAlignment = HorizontalAlignment.Left;
            buttons.Children.Add(block);
        }
        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (incoming.HasRoom)
        {
            right.Children.Add(Button("Decline", Id("decline"), () => exchanges.Answer(incoming, SuperDropAnswer.Decline, Route)));
            var accept = Button("Accept", Id("accept"), () => exchanges.Answer(incoming, SuperDropAnswer.Accept, Route));
            accept.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
            right.Children.Add(accept);
        }
        else right.Children.Add(Button("Close", Id("decline"), () => exchanges.Answer(incoming, SuperDropAnswer.Decline, Route)));
        Grid.SetColumn(right, 1);
        buttons.Children.Add(right);
        column.Children.Add(buttons);
        return Frame(column);
    }

    private SuperDropAnswerRoute Route => style == SuperDropCardStyle.Map ? SuperDropAnswerRoute.Card : SuperDropAnswerRoute.Popover;

    private FrameworkElement Items(SuperDropMessage.Offer offer)
    {
        var panel = new StackPanel { Spacing = 2 };
        if (offer.IsOneFile)
        {
            panel.Children.Add(Text($"{SuperDropOfferText.SafeName(offer.Name)} · {SuperDropSizeText.Format(offer.Size)}", "BodyTextBlockStyle", "TextFillColorPrimaryBrush", Id("items")));
            return panel;
        }
        var shown = SuperDropOfferText.TopNames(offer).Take(SuperDropMessage.Offer.MaxItems).ToList();
        foreach (var (name, folder) in shown)
        {
            var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            line.Children.Add(SuperDropLook.Glyph(this, folder ? "\uE8B7" : "\uE7C3", 14, "TextFillColorSecondaryBrush"));
            line.Children.Add(Text(name, "BodyTextBlockStyle", "TextFillColorPrimaryBrush"));
            panel.Children.Add(line);
        }
        var more = offer.Top - shown.Count;
        AutomationProperties.SetAutomationId(panel, Id("items"));
        if (more > 0) panel.Children.Add(Text($"and {more:N0} more", "CaptionTextBlockStyle", "TextFillColorSecondaryBrush", Id("more")));
        panel.Children.Add(Text($"{Formatting.ItemCount(offer.ItemCount)} · {SuperDropSizeText.Format(offer.Size)}", "CaptionTextBlockStyle", "TextFillColorSecondaryBrush", Id("size")));
        return panel;
    }

    private TextBlock Text(string text, string styleName, string brush, string? id = null)
    {
        var block = new TextBlock
        {
            Text = text, Style = (Style)Application.Current.Resources[styleName], Foreground = SuperDropLook.Brush(this, brush),
            TextWrapping = TextWrapping.Wrap, HorizontalAlignment = HorizontalAlignment.Left, IsTextSelectionEnabled = false,
        };
        if (id is not null) AutomationProperties.SetAutomationId(block, id);
        return block;
    }

    private static Button Button(string text, string id, Action run)
    {
        var button = new Button { Content = text, MinWidth = 76 };
        AutomationProperties.SetAutomationId(button, id);
        button.Click += (_, _) => run();
        return button;
    }

    private FrameworkElement Frame(FrameworkElement content)
    {
        if (style == SuperDropCardStyle.Popover) { content.Margin = new Thickness(0, 4, 0, 8); return content; }
        return new Border
        {
            Child = content, Padding = new Thickness(18, 14, 18, 14), CornerRadius = new CornerRadius(8), MaxWidth = 560, HorizontalAlignment = HorizontalAlignment.Center,
            Background = SuperDropLook.Brush(this, "CardBackgroundFillColorDefaultBrush"),
            BorderBrush = SuperDropLook.Brush(this, "CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1),
        };
    }
}

/// <summary>"ANNA-MBP wants to trust this PC — code 482 913" with no file at all (§14.6).</summary>
public sealed class SuperDropPairingCard : ContentControl
{
    private readonly SuperDropExchanges exchanges;
    private readonly SuperDropPairingInfo info;
    private readonly SuperDropCardStyle style;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private Action<SuperDropPairingInfo>? onChanged;

    public SuperDropPairingCard(SuperDropExchanges exchanges, SuperDropPairingInfo info, SuperDropCardStyle style)
    {
        (this.exchanges, this.info, this.style) = (exchanges, info, style);
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        Loaded += (_, _) => { onChanged = _ => queue.TryEnqueue(Rebuild); info.Changed += onChanged; Rebuild(); };
        Unloaded += (_, _) => { if (onChanged is not null) info.Changed -= onChanged; };
    }

    private string Id(string name) => $"superdrop.pair-request.{(style == SuperDropCardStyle.Map ? "map" : "popover")}.{name}";

    private void Rebuild()
    {
        var peer = SuperDropExchanges.Plain(info.Peer.Name);
        var column = new StackPanel { Spacing = 8 };
        var title = new TextBlock { Text = SuperDropTrustText.RequestTitle(peer), Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetAutomationId(title, Id("title"));
        column.Children.Add(title);
        if (info.Code is { } code)
        {
            var text = new TextBlock { Text = info.Result is null ? SuperDropTrustText.AskThemLine(code) : "Code " + code, TextWrapping = TextWrapping.Wrap };
            AutomationProperties.SetAutomationId(text, Id("code"));
            column.Children.Add(text);
        }
        if (info.Result is { } result)
        {
            var said = new TextBlock { Text = PairingWords.Result(result, peer), TextWrapping = TextWrapping.Wrap, Foreground = SuperDropLook.Brush(this, "TextFillColorSecondaryBrush") };
            AutomationProperties.SetAutomationId(said, Id("waiting"));
            column.Children.Add(said);
        }
        else if (info.NeedsPress)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            var no = new Button { Content = "Not now", MinWidth = 76 };
            AutomationProperties.SetAutomationId(no, Id("not-now"));
            no.Click += (_, _) => exchanges.Engine?.PairingPress(info.Id, false);
            var yes = new Button { Content = "They match", MinWidth = 76, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
            AutomationProperties.SetAutomationId(yes, Id("match"));
            yes.Click += (_, _) => exchanges.Engine?.PairingPress(info.Id, true);
            row.Children.Add(no);
            row.Children.Add(yes);
            column.Children.Add(row);
        }
        else if (info.MyPress == true)
        {
            var wait = new TextBlock { Text = SuperDropTrustText.WaitingForThem(peer), Foreground = SuperDropLook.Brush(this, "TextFillColorSecondaryBrush") };
            AutomationProperties.SetAutomationId(wait, Id("waiting"));
            column.Children.Add(wait);
        }
        Content = style == SuperDropCardStyle.Popover ? column : new Border
        {
            Child = column, Padding = new Thickness(18, 14, 18, 14), CornerRadius = new CornerRadius(8), MaxWidth = 560, HorizontalAlignment = HorizontalAlignment.Center,
            Background = SuperDropLook.Brush(this, "CardBackgroundFillColorDefaultBrush"),
            BorderBrush = SuperDropLook.Brush(this, "CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1),
        };
    }
}

/// <summary>The code of a pairing this PC began, with its two buttons, at the top of the map: the same card the other side has (§14.3).</summary>
public sealed class SuperDropPairingStartedCard : ContentControl
{
    private readonly SuperDropExchanges exchanges;
    private readonly SuperDropPairingInfo info;
    private readonly DispatcherQueue queue = DispatcherQueue.GetForCurrentThread();
    private Action<SuperDropPairingInfo>? onChanged;

    public SuperDropPairingStartedCard(SuperDropExchanges exchanges, SuperDropPairingInfo info)
    {
        (this.exchanges, this.info) = (exchanges, info);
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        Loaded += (_, _) => { onChanged = _ => queue.TryEnqueue(Rebuild); info.Changed += onChanged; Rebuild(); };
        Unloaded += (_, _) => { if (onChanged is not null) info.Changed -= onChanged; };
    }

    private void Rebuild()
    {
        var peerId = info.Peer.Id.Text;
        var peer = SuperDropExchanges.Plain(info.Peer.Name);
        var column = new StackPanel { Spacing = 8 };
        var title = new TextBlock { Text = $"Trust “{peer}”?", Style = (Style)Application.Current.Resources["BodyStrongTextBlockStyle"], TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetAutomationId(title, "superdrop.pair-card.title:" + peerId);
        column.Children.Add(title);
        var text = new TextBlock { Text = info.Code is { } code ? SuperDropTrustText.CodeLine(code, peer) : "Waiting for the code…", TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetAutomationId(text, "superdrop.pair-card.code:" + peerId);
        column.Children.Add(text);
        if (info.NeedsPress)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            var no = new Button { Content = "They don’t match", MinWidth = 76 };
            AutomationProperties.SetAutomationId(no, "superdrop.pair-no-match:" + peerId);
            no.Click += (_, _) => exchanges.Engine?.PairingPress(info.Id, false);
            var yes = new Button { Content = "They match", MinWidth = 76, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
            AutomationProperties.SetAutomationId(yes, "superdrop.pair-match:" + peerId);
            yes.Click += (_, _) => exchanges.Engine?.PairingPress(info.Id, true);
            row.Children.Add(no);
            row.Children.Add(yes);
            column.Children.Add(row);
        }
        else if (info.MyPress == true)
        {
            var wait = new TextBlock { Text = SuperDropTrustText.WaitingForThem(peer), Foreground = SuperDropLook.Brush(this, "TextFillColorSecondaryBrush") };
            AutomationProperties.SetAutomationId(wait, "superdrop.pair-waiting:" + peerId);
            column.Children.Add(wait);
        }
        Content = new Border
        {
            Child = column, Padding = new Thickness(18, 14, 18, 14), CornerRadius = new CornerRadius(8), MaxWidth = 560, HorizontalAlignment = HorizontalAlignment.Center,
            Background = SuperDropLook.Brush(this, "CardBackgroundFillColorDefaultBrush"),
            BorderBrush = SuperDropLook.Brush(this, "CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1),
        };
    }
}

internal static class SuperDropQuestionWords
{
    /// <summary>The system as a person reads it ("Windows" and "Mac", as the map says them).</summary>
    public static string System(string token) => token.StartsWith("win", StringComparison.OrdinalIgnoreCase) ? "Windows" : token.Equals("mac", StringComparison.OrdinalIgnoreCase) ? "Mac" : token;
}

internal static class PairingWords
{
    public static string Result(SuperDropPairingResult result, string peer) => result.Kind switch
    {
        SuperDropPairingResultKind.Trusted => SuperDropTrustText.TrustedLine(peer),
        SuperDropPairingResultKind.Rejected => SuperDropTrustText.Mismatch(peer),
        SuperDropPairingResultKind.TimedOut => SuperDropTrustText.PairingTimedOut(peer),
        _ => SuperDropTrustText.PairingFailed(peer),
    };
}

/// <summary>"3 names were changed": old → new, the first 100 (§11.8).</summary>
public static class SuperDropNamesDialog
{
    public static async Task ShowAsync(WindowContext window, SuperDropTransferBase transfer, SuperDropNamesReport names)
    {
        if (window.Root?.XamlRoot is not { } xamlRoot) return;
        var list = new StackPanel { Spacing = 4 };
        foreach (var change in names.Changes.Take(100))
        {
            var line = new TextBlock { Text = $"{change.From}  →  {change.To}", TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
            AutomationProperties.SetAutomationId(line, "superdrop.names.line");
            list.Children.Add(line);
        }
        if (names.Count > names.Changes.Count)
            list.Children.Add(new TextBlock { Text = $"and {names.Count - names.Changes.Count:N0} more", Foreground = SuperDropLook.Brush(window.Root, "TextFillColorSecondaryBrush") });
        var scroll = new ScrollViewer { Content = list, MaxHeight = 360, MinWidth = 380 };
        AutomationProperties.SetAutomationId(scroll, "superdrop.names.list");
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root.ActualTheme, Title = SuperDropExchanges.NamesSentence(names.Count, transfer is SuperDropIncoming, SuperDropExchanges.Plain(transfer.Peer.Name)),
            Content = scroll, CloseButtonText = "Close", DefaultButton = ContentDialogButton.Close,
        };
        AutomationProperties.SetAutomationId(dialog, "dialog");
        try { await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException) { }
    }
}
