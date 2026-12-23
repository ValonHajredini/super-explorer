using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using System.Net;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>A question that came through other computers and waits for this PC's person (the card is the ordinary question's: the same admitter let it through).</summary>
public sealed class SuperDropPassedOnAsk
{
    public required byte[] Number { get; init; }
    public required SuperDropId Sender { get; init; }
    public required string SenderName { get; init; }
    public required byte[] SenderKey { get; init; }
    public required byte[] Reply { get; init; }
    public required ushort Port { get; init; }
    public required IReadOnlyList<SuperDropPassOnAddress> Addresses { get; init; }
    public required uint Files { get; init; }
    public required ulong TotalBytes { get; init; }
    public required string Text { get; init; }
    public DateTimeOffset Arrived { get; init; } = DateTimeOffset.UtcNow;
    public string Hex => SuperDropRadioBytes.Hex(Number);
}

/// <summary>NB16 (§23.5–§23.9): a sealed question to a far computer, its answer back, and the one-time ticket that spares the second question. Files never travel by Bluetooth.</summary>
public sealed partial class SuperDropPassOnCenter
{
    private readonly SuperDropPassOnRelay relay = new();
    private readonly SuperDropPassOnNumbers replay = new(SuperDropPassOnLimits.ReplayCapacity, SuperDropPassOnLimits.ReplaySeconds);
    private readonly SuperDropPassOnTickets tickets = new();
    private readonly Dictionary<string, SentQuestion> sent = [];
    private readonly List<SuperDropPassedOnAsk> asked = [];
    private readonly List<DateTimeOffset> ownSends = [];
    private readonly object ticketGate = new();
    private int questionsSent, answersGot, questionsGot, answersSent, noRoad, refusedBlocked, refusedLimited, replayRefused, badEnvelopes, ticketsMade, ticketsSpent, expired, passedOn;
    private (string Hex, SuperDropId Sender, uint Files, ulong Bytes)? lastMade;
    private string ticketProbe = "";
    private string lastRoute = "", lastSentence = "";

    private sealed record SentQuestion(byte[] Number, SuperDropId Peer, TaskCompletionSource<SuperDropAnswerSeen> Done, uint Files, ulong Bytes, DateTimeOffset Expires);
    private sealed record SuperDropAnswerSeen(SuperDropPassOnAnswer.Verdicts Verdict, byte[] Ticket, ushort Port, IReadOnlyList<SuperDropPassOnAddress> Addresses, SuperDropId From);

    public IReadOnlyList<SuperDropPassedOnAsk> Asked => asked;
    public string LastSentence => lastSentence;

    private void TeardownExchange()
    {
        foreach (var q in sent.Values) q.Done.TrySetCanceled();
        sent.Clear();
        asked.Clear();
    }

    private ISuperDropIdentityKey? IdentityKey() => service.Identity is { } i ? new SuperDropIdentityKey(i) : null;

    // ---- hearing an envelope

    private void Heard(byte[] bytes)
    {
        envelopesHeard++;
        var now = DateTimeOffset.UtcNow;
        var measured = bluetooth.MeasuredTokens();
        var decision = relay.Decide(bytes, now, bluetooth.OwnTokenSet().ToHashSet(), Help && bluetooth.Enabled, service.Visibility == SuperDropVisibility.Nobody, measured.Count > 0);
        switch (decision)
        {
            case SuperDropPassOnDecision.Open:
                if (SuperDropPassOnEnvelope.Parse(bytes) is { IsSuccess: true } parsed) Open(parsed.Value!);
                break;
            case SuperDropPassOnDecision.Pass pass:
                passedOn++;
                _ = PassAsync(pass.Envelope, measured);   // a relay shows nothing, opens nothing, remembers only the number
                break;
        }
    }

    /// <summary>A short link may fail (one holder at a time, a busy radio): the same sealed envelope goes out again a few times, every 4 s, while it still matters. Duplicates die in the seen sets.</summary>
    private async Task RepeatAsync(SuperDropPassOnEnvelope envelope, Func<bool> stillWanted, int times)
    {
        for (var i = 0; i < times && stillWanted(); i++)
        {
            await PassAsync(envelope, bluetooth.MeasuredTokens());
            await Task.Delay(4000);
        }
    }

    private async Task PassAsync(SuperDropPassOnEnvelope envelope, IReadOnlyList<(byte[] Token, double Metres)> measured)
    {
        var frame = SuperDropPassOnLink.Encode(envelope.Bytes);
        foreach (var (token, _) in measured.Take(SuperDropPassOnLimits.ConcurrentPasses))
        {
            try
            {
                var link = await bluetooth.OpenLinkToTokenAsync(token);
                if (link is null) continue;
                link.Send(frame);
                await Task.Delay(400);
                link.Close();
            }
            catch (Exception e) when (e is IOException or InvalidOperationException) { }
        }
    }

    private void Open(SuperDropPassOnEnvelope envelope)
    {
        if (IdentityKey() is not { } identity) return;
        var now = DateTimeOffset.UtcNow;
        var opened = SuperDropPassOnMessage.Open(envelope, identity, now);
        if (!opened.IsSuccess) { badEnvelopes++; if (opened.Error == SuperDropPassOnError.Expired) expired++; return; }
        var value = opened.Value!;
        if (!replay.Insert(value.Number, now)) { replayRefused++; return; }
        if (value.Type == SuperDropPassOn.TypeQuestion) Question(value, now);
        else if (value.Type == SuperDropPassOn.TypeAnswer) Answer(value);
        else badEnvelopes++;
    }

    private sealed class Admitter(SuperDropService service) : ISuperDropPassOnAdmitter
    {
        public SuperDropPassOnAdmission Admit(SuperDropId sender) => service.Admitter.Admit(sender) switch
        {
            { Kind: SuperDropAdmissionKind.Blocked } => new SuperDropPassOnAdmission.Blocked(),
            { Kind: SuperDropAdmissionKind.Limited } a => new SuperDropPassOnAdmission.Limited(a.WaitSeconds),
            _ => new SuperDropPassOnAdmission.Show(),
        };
    }

    private void Question(SuperDropPassOnMessage.Opened opened, DateTimeOffset now)
    {
        // the same admitter as a direct question: block, "who can see this PC" and the stranger limits, before any card, sound or badge exists
        switch (SuperDropPassOnReceiving.Judge(opened, new Admitter(service)))
        {
            case SuperDropPassOnReceiving.Verdict.Malformed: badEnvelopes++; return;
            case SuperDropPassOnReceiving.Verdict.RefusedBlocked: questionsGot++; refusedBlocked++; return;
            case SuperDropPassOnReceiving.Verdict.RefusedLimited: questionsGot++; refusedLimited++; return;
            case SuperDropPassOnReceiving.Verdict.Show show:
                questionsGot++;
                var q = show.Question;
                asked.Add(new SuperDropPassedOnAsk
                {
                    Number = opened.Number, Sender = opened.Sender, SenderName = q.Name, SenderKey = opened.SenderKey, Reply = q.Reply, Port = q.Port, Addresses = q.Addresses,
                    Files = q.Files, TotalBytes = q.TotalBytes, Text = q.Text, Arrived = now,
                });
                SuperDropSeams.Refresh();
                break;
        }
    }

    // ---- the far side's person answers

    public async Task AcceptAsync(SuperDropPassedOnAsk ask)
    {
        if (!asked.Contains(ask)) return;
        var endpoint = await FindRoadAsync(ask.Sender, ask.Addresses, ask.Port);
        var name = ask.SenderName.Length == 0 ? SuperDropName.Fallback(ask.Sender) : ask.SenderName;
        if (endpoint is null)
        {
            noRoad++;
            Reply(ask, SuperDropPassOnAnswer.Verdicts.NoRoad, new byte[16]);
            lastSentence = SuperDropPassOnText.NoNetwork("PC", name);
            SuperDropSeams.Refresh();
            return;
        }
        var digest = SuperDropPassOnTickets.Digest(ask.Files, ask.TotalBytes);
        byte[] ticket;
        lock (ticketGate) ticket = tickets.Make(ask.Sender, digest, DateTimeOffset.UtcNow) ?? new byte[16];
        ticketsMade++;
        if (e2e) lastMade = (SuperDropRadioBytes.Hex(ticket), ask.Sender, ask.Files, ask.TotalBytes);
        Reply(ask, SuperDropPassOnAnswer.Verdicts.Accept, ticket);
        SuperDropSeams.Refresh();
    }

    public void Decline(SuperDropPassedOnAsk ask)
    {
        if (!asked.Contains(ask)) return;
        Reply(ask, SuperDropPassOnAnswer.Verdicts.Decline, new byte[16]);
        SuperDropSeams.Refresh();
    }

    private void Reply(SuperDropPassedOnAsk ask, SuperDropPassOnAnswer.Verdicts verdict, byte[] ticket)
    {
        asked.Remove(ask);
        if (IdentityKey() is not { } identity) return;
        var sentAt = (uint)DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        var answer = new SuperDropPassOnAnswer(identity.PublicKey, sentAt, ask.Number, verdict, ticket, (ushort)service.Port, verdict == SuperDropPassOnAnswer.Verdicts.Accept ? OwnAddresses() : []);
        if (answer.Unsigned() is not { } unsigned) return;
        var number = System.Security.Cryptography.RandomNumberGenerator.GetBytes(SuperDropPassOn.NumberBytes);
        var made = SuperDropPassOnMessage.Make(SuperDropPassOn.TypeAnswer, number, unsigned, sentAt, ask.Reply, ask.SenderKey, identity);
        if (!made.IsSuccess) return;
        relay.Seen.Insert(number, DateTimeOffset.UtcNow);
        answersSent++;
        _ = RepeatAsync(made.Value!, () => true, 4);
    }

    // ---- the sender's side

    private void Answer(SuperDropPassOnMessage.Opened opened)
    {
        if (SuperDropPassOnAnswer.Parse(opened.Unsigned) is not { } a || !a.IdentityKey.AsSpan().SequenceEqual(opened.SenderKey)) { badEnvelopes++; return; }
        var key = SuperDropRadioBytes.Hex(a.Question);
        if (!sent.TryGetValue(key, out var question) || question.Peer != opened.Sender || question.Expires <= DateTimeOffset.UtcNow) { badEnvelopes++; return; }
        sent.Remove(key);
        answersGot++;
        question.Done.TrySetResult(new SuperDropAnswerSeen(a.Verdict, a.Ticket, a.Port, a.Addresses, opened.Sender));
    }

    /// <summary>The gate of a send to a far computer (§23.8): the sealed question, then the answer, then a road. Null = this computer cannot be asked that way.</summary>
    public SuperDropSendGate? GateFor(SuperDropId to)
    {
        if (!ExchangeAvailable) return null;
        return async (outgoing, offer, cancel) =>
        {
            var name = outgoing.Peer.Name;
            if (!await Task.FromResult(CanAsk(to, out var token))) return new SuperDropSendGateResult(null, null, SuperDropOutgoingState.Failed, SuperDropPassOnText.CannotReach(name));
            var number = System.Security.Cryptography.RandomNumberGenerator.GetBytes(SuperDropPassOn.NumberBytes);
            var done = new TaskCompletionSource<SuperDropAnswerSeen>(TaskCreationOptions.RunContinuationsAsynchronously);
            var now = DateTimeOffset.UtcNow;
            sent[SuperDropRadioBytes.Hex(number)] = new SentQuestion(number, to, done, (uint)offer.Top, (ulong)offer.Size, now.AddSeconds(SuperDropReceiving.AnswerSeconds + 10));
            if (!SendQuestion(to, offer, token!, number)) { sent.Remove(SuperDropRadioBytes.Hex(number)); return new SuperDropSendGateResult(null, null, SuperDropOutgoingState.Failed, SuperDropPassOnText.CannotReach(name)); }
            SuperDropAnswerSeen seen;
            try
            {
                using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
                timeout.CancelAfter(TimeSpan.FromSeconds(SuperDropReceiving.AnswerSeconds + 5));
                seen = await done.Task.WaitAsync(timeout.Token);
            }
            catch (OperationCanceledException) when (!cancel.IsCancellationRequested) { sent.Remove(SuperDropRadioBytes.Hex(number)); return new SuperDropSendGateResult(null, null, SuperDropOutgoingState.NoAnswer, $"{name} didn’t answer."); }
            catch (OperationCanceledException) { sent.Remove(SuperDropRadioBytes.Hex(number)); return new SuperDropSendGateResult(null, null, SuperDropOutgoingState.Cancelled, "Cancelled."); }
            switch (seen.Verdict)
            {
                case SuperDropPassOnAnswer.Verdicts.Decline: return new SuperDropSendGateResult(null, null, SuperDropOutgoingState.Declined, $"{name} said no.");
                case SuperDropPassOnAnswer.Verdicts.NoRoad: return NoRoadResult(name);
            }
            var road = await FindRoadAsync(seen.From, seen.Addresses, seen.Port);
            if (road is null) return NoRoadResult(name);
            return new SuperDropSendGateResult(SuperDropRadioBytes.Hex(seen.Ticket), [road], null, null);
        };
    }

    private SuperDropSendGateResult NoRoadResult(string name)
    {
        noRoad++;
        lastSentence = SuperDropPassOnText.NoNetwork("PC", name);
        return new SuperDropSendGateResult(null, null, SuperDropOutgoingState.Failed, lastSentence);
    }

    /// <summary>The route of §23.8: only a computer seen through others, with its key stored, while this PC helps pass on.</summary>
    private bool CanAsk(SuperDropId to, out byte[]? token)
    {
        token = null;
        var have = reachedTokens.TryGetValue(to, out var far);
        var haveKey = service.Trust.Book().TrustedEntry(to)?.Key is not null;
        var route = SuperDropPassOnRoute.Choose(false, have ? (far.Token, far.Steps) : null, haveKey, Help);
        lastRoute = route.Word;
        if (route is SuperDropPassOnRoute.PassOn p) { token = p.Token; return true; }
        if (!have) lastRoute = "not reached through anyone";
        else if (!Help) lastRoute = "this PC does not help pass on";
        else lastRoute = "no key stored";
        return false;
    }

    private bool SendQuestion(SuperDropId to, SuperDropMessage.Offer offer, byte[] token, byte[] number)
    {
        if (IdentityKey() is not { } identity || bluetooth.OwnTokenNow() is not { } reply || service.Trust.Book().TrustedEntry(to)?.Key is not { } key) return false;
        var now = DateTimeOffset.UtcNow;
        ownSends.RemoveAll(t => (now - t).TotalSeconds >= 60);
        if (ownSends.Count >= SuperDropPassOnLimits.OwnPerMinute) return false;
        var sentAt = (uint)now.ToUnixTimeSeconds();
        static string Clip(string text, int bytes)
        {
            var o = new System.Text.StringBuilder();
            foreach (var rune in text.EnumerateRunes()) { if (System.Text.Encoding.UTF8.GetByteCount(o.ToString()) + rune.Utf8SequenceLength > bytes) break; o.Append(rune.ToString()); }
            return o.ToString();
        }
        var label = SuperDropOfferText.Label(offer);
        var question = new SuperDropPassOnQuestion(identity.PublicKey, sentAt, reply, (ushort)service.Port, OwnAddresses(), (uint)offer.Top, (ulong)Math.Max(0, offer.Size),
            Clip(label, SuperDropPassOnQuestion.MaxTextBytes), Clip(service.MyName, SuperDropPassOnQuestion.MaxNameBytes));
        if (question.Unsigned() is not { } unsigned) return false;
        var made = SuperDropPassOnMessage.Make(SuperDropPassOn.TypeQuestion, number, unsigned, sentAt, token, key, identity);
        if (!made.IsSuccess) return false;
        ownSends.Add(now);
        relay.Seen.Insert(number, now);
        questionsSent++;
        var hex = SuperDropRadioBytes.Hex(number);
        _ = RepeatAsync(made.Value!, () => sent.ContainsKey(hex), 8);
        return true;
    }

    // ---- roads (§23.8)

    private IReadOnlyList<SuperDropPassOnAddress> OwnAddresses()
    {
        var mode = e2e ? Environment.GetEnvironmentVariable("SE_SUPERDROP_PASSON_ADDRESSES") : null;
        IEnumerable<string> texts = mode switch { "none" => [], "loopback" => ["127.0.0.1"], _ => service.MyAddresses };
        return texts.Select(SuperDropPassOnAddress.ParseIPv4).Where(a => a is not null).Select(a => a!).Take(SuperDropPassOnQuestion.MaxAddresses).ToList();
    }

    private bool e2e => services.Environment.IsE2E;

    /// <summary>The first address that really answers as that very computer (the TLS key must give its ID).</summary>
    private async Task<SuperDropEndpoint?> FindRoadAsync(SuperDropId peer, IReadOnlyList<SuperDropPassOnAddress> addresses, int port)
    {
        if (service.EndpointsOf(peer).FirstOrDefault() is { } known) return known;
        if (port == 0 || service.Identity is not { } identity) return null;
        foreach (var address in addresses)
        {
            if (!IPAddress.TryParse(address.HostText, out var ip)) continue;
            try
            {
                using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                await using var line = await SuperDropTlsConnector.ConnectAsync(identity, new IPEndPoint(ip, port), peer, null, timeout.Token);
                line.Abort();
                return new SuperDropEndpoint(ip, port, SuperDropRoadKind.Other);
            }
            catch (Exception e) when (e is IOException or System.Net.Sockets.SocketException or OperationCanceledException or SuperDropTlsException) { }
        }
        return null;
    }

    /// <summary>A ticket a line presents with its offer: spent once, for this sender and the offer it was made for (§23.8).</summary>
    public bool SpendTicket(SuperDropId sender, SuperDropMessage.Offer offer)
    {
        if (offer.Ticket.Length != 32 || SuperDropRadioBytes.FromHex(offer.Ticket) is not { Length: 16 } ticket) return false;
        bool ok;
        lock (ticketGate) ok = tickets.Spend(ticket, sender, SuperDropPassOnTickets.Digest((uint)offer.Top, (ulong)Math.Max(0, offer.Size)), DateTimeOffset.UtcNow);
        if (ok) ticketsSpent++;
        return ok;
    }

    /// <summary>Test only: presents the last ticket this PC made the way a line would — again, for other items, or as another sender — and records what the rules said.</summary>
    public void ProbeTicket(string mode)
    {
        if (!e2e || lastMade is not { } m || SuperDropRadioBytes.FromHex(m.Hex) is not { } ticket) return;
        var sender = mode == "sender" ? service.MyId ?? m.Sender : m.Sender;
        var files = mode == "other" ? m.Files + 1 : m.Files;
        bool ok;
        lock (ticketGate) ok = tickets.Spend(ticket, sender, SuperDropPassOnTickets.Digest(files, m.Bytes), DateTimeOffset.UtcNow);
        ticketProbe = $"{mode}:{(ok ? "accepted" : "refused")}";
    }

    private object ExchangeState() => new
    {
        ticketProbe,
        questionsSent, answersGot, questionsGot, answersSent, noRoad, refusedBlocked, refusedLimited, replayRefused, badEnvelopes, ticketsMade, ticketsSpent, expired, passedOn,
        pending = sent.Count, asking = asked.Count, tickets = tickets.Count, route = lastRoute, sentence = lastSentence,
        asked = asked.Select(a => new { from = a.SenderName, text = a.Text, files = a.Files }).ToList(),
    };
}

internal static class SuperDropPassOnCards
{
    public static FrameworkElement? Cards(WindowContext window)
    {
        var center = SuperDropPassOnCenter.For(window.Services);
        var stack = new StackPanel { Spacing = 8 };
        foreach (var ask in center.Asked.ToList()) stack.Children.Add(Card(center, ask));
        if (center.LastSentence.Length > 0 && center.Asked.Count == 0)
        {
            var note = new TextBlock { Text = center.LastSentence, TextWrapping = TextWrapping.Wrap, HorizontalAlignment = HorizontalAlignment.Center };
            AutomationProperties.SetAutomationId(note, "superdrop.passon.sentence");
            stack.Children.Add(note);
        }
        return stack.Children.Count == 0 ? null : stack;
    }

    private static FrameworkElement Card(SuperDropPassOnCenter center, SuperDropPassedOnAsk ask)
    {
        var name = ask.SenderName.Length == 0 ? SuperDropName.Fallback(ask.Sender) : ask.SenderName;
        var panel = new StackPanel { Spacing = 8 };
        TextBlock Line(string text, string id, bool bold = false, bool dim = false)
        {
            var b = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, FontWeight = bold ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal, Opacity = dim ? 0.72 : 1 };
            AutomationProperties.SetAutomationId(b, id);
            return b;
        }
        panel.Children.Add(Line($"“{name}” wants to send you {ask.Text}", "superdrop.passon.card.title", bold: true));
        panel.Children.Add(Line("The question came through other computers by Bluetooth. The files will come over the network.", "superdrop.passon.card.note", dim: true));
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var accept = new Button { Content = "Accept", MinWidth = 96, Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
        AutomationProperties.SetAutomationId(accept, "superdrop.passon.card.accept");
        accept.Click += (_, _) => _ = center.AcceptAsync(ask);
        var decline = new Button { Content = "Decline", MinWidth = 96 };
        AutomationProperties.SetAutomationId(decline, "superdrop.passon.card.decline");
        decline.Click += (_, _) => center.Decline(ask);
        row.Children.Add(accept);
        row.Children.Add(decline);
        panel.Children.Add(row);
        var border = new Border { Padding = new Thickness(16), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Child = panel, MaxWidth = 560, HorizontalAlignment = HorizontalAlignment.Center };
        border.Loaded += (_, _) =>
        {
            border.Background = SuperDropLook.Brush(border, "CardBackgroundFillColorDefaultBrush");
            border.BorderBrush = SuperDropLook.Brush(border, "CardStrokeColorDefaultBrush");
        };
        return border;
    }
}
