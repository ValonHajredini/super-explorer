using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.Core;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>
/// The send lane of Super Drop (w_45 and after): sending, the question card, transfers in the list, trust, connecting by address and sending from
/// anywhere. It fills the places the map lane left (<see cref="SuperDropSeams"/>); the engine behind it is <see cref="SuperDropExchanges"/>.
/// </summary>
public sealed class SuperDropSendFeature : Feature
{
    public override void Register(AppRegistry app)
    {
        SuperDropExchanges.Install();
        // every window is watched, so what arrives can be selected where its folder is shown
        app.Overlays.Add(new OverlayContribution("superdrop.send.host", 92, window =>
        {
            SuperDropExchanges.For(window.Services).Watch(window);
            return null;
        }));

        SuperDropSendAnywhere.Register(app);
        SuperDropSeams.HistoryPage = window => new SuperDropHistoryPage(window);
        app.Commands.Add(new Command("superdrop.show-history", 603, "Show Super Drop history", c => { SuperDropService.For(c.Window.Services).SetPage(SuperDropPage.History); return Task.CompletedTask; })
        {
            When = c => c.Pane.IsSuperDrop, Checked = c => SuperDropService.For(c.Window.Services).Settings.Page == SuperDropPage.History,
            Menu = new MenuPlacement("View", 14), MenuHidden = c => !c.Pane.IsSuperDrop,
        });
        SuperDropSeams.NodeClicked = (window, peer) => SuperDropExchanges.For(window.Services).NodeClicked(window, peer);
        SuperDropSeams.DecorateNode = (window, button, current) => SuperDropSendAnywhere.MakeDropTarget(window, button, current);
        app.Commands.Add(new Command("superdrop.choose-cancel", 634, "Cancel choosing a computer", c => { SuperDropExchanges.For(c.Window.Services).EndChoose(); return Task.CompletedTask; })
        {
            Keys = KeyChord.Parse("escape"), When = c => SuperDropExchanges.For(c.Window.Services).Choosing is not null, MenuHidden = _ => true,
        });
        SuperDropSeams.SendFiles = (window, peer) => SuperDropSending.SendAsync(window, peer, folders: false);
        SuperDropSeams.TopCards.Add(new SuperDropCardContribution("superdrop.questions", 10, window => SuperDropSending.Cards(window)));
        SuperDropSeams.TopCards.Add(new SuperDropCardContribution("superdrop.why", 800, window => SuperDropWhy.Panel(window)));
        SuperDropSeams.Footer.Add(new SuperDropCardContribution("superdrop.why-link", 900, window => SuperDropWhy.Link(window)));
        SuperDropSeams.NodeBelow.Add(new SuperDropNodeContribution("superdrop.status", 10, context => SuperDropNodeStatus.Create(context)));
        SuperDropSeams.NodeMenu.Add(new SuperDropMenuContribution("superdrop.send-folder", 10, "Send folder…", (window, peer) => SuperDropSending.SendAsync(window, peer, folders: true))
        { When = peer => peer.CanSend });
        SuperDropSeams.NodeMenu.Add(new SuperDropMenuContribution("superdrop.trust", 20, "Trust…", (window, peer) =>
        {
            SuperDropExchanges.For(window.Services).StartTrust(peer.Id);
            return Task.CompletedTask;
        })
        { When = peer => !peer.Trusted && !peer.Blocked });
        SuperDropSeams.StateExtras.Add(new SuperDropStateContribution("superdrop.send", 10, window => SuperDropSendState.Describe(window)));

        app.Commands.Add(new Command("superdrop.diagnose", 636, "Don’t see a computer?", c =>
        {
            SuperDropWhy.For(c.Window.Services).Toggle(true);
            return Task.CompletedTask;
        })
        { When = c => c.Pane.IsSuperDrop, Menu = new MenuPlacement("File", 47), MenuHidden = c => !c.Pane.IsSuperDrop });
        app.Commands.Add(new Command("superdrop.connect", 637, "Connect to a computer by address…", c => SuperDropConnectUi.AskAsync(c.Window))
        { When = c => c.Pane.IsSuperDrop, Menu = new MenuPlacement("File", 47), MenuHidden = c => !c.Pane.IsSuperDrop });
        foreach (var (name, action) in new[] { ("accept", "accept"), ("decline", "decline"), ("show", "show"), ("cancel", "cancel") })
            app.TestCommands.Add(new TestCommandContribution("superdrop.test.notification." + name, 25, (window, _) =>
            {
                // the newest toast of its kind, pressed through the same entry the real activation uses (no window needed)
                var exchanges = SuperDropExchanges.For(window.Services);
                var delivered = (exchanges.Notifier as SuperDropNotifierBase)?.Delivered ?? [];
                var item = delivered.LastOrDefault(d => name == "show" ? d.Path is not null : d.Category is SuperDropNotificationCategory.Question or SuperDropNotificationCategory.Receiving);
                if (item is null) return Task.FromResult<object?>("none");
                exchanges.ToastActivated(new Dictionary<string, string> { ["action"] = action, ["transferID"] = item.Id, ["path"] = item.Path ?? "", ["run"] = exchanges.RunToken });
                return Task.FromResult<object?>("pressed");
            }));
        // the app believes it is in the background (a second notification is for a person who did not see it happen) or in front again
        foreach (var (name, active) in new[] { ("app-inactive", false), ("app-active", true) })
            app.TestCommands.Add(new TestCommandContribution("superdrop.test." + name, 26, (window, _) =>
            {
                SuperDropExchanges.For(window.Services).ActiveProbe = () => active;
                return Task.FromResult<object?>("done");
            }));
        app.TestCommands.Add(new TestCommandContribution("superdrop.test.connect-to", 24, async (window, _) =>
        {
            var file = Path.Combine(window.Services.Environment.UserData, "e2e-superdrop-connect.json");
            if (!File.Exists(file)) return "no job";
            using var doc = System.Text.Json.JsonDocument.Parse(File.ReadAllText(file));
            File.Delete(file);
            var address = doc.RootElement.GetProperty("address").GetString() ?? "";
            return await SuperDropExchanges.For(window.Services).ConnectAsync(address) ?? "ok";
        }));
        app.Commands.Add(new Command("superdrop.send-folder", 620, "Send folder…", c => SendCommand(c, folders: true))
        {
            When = c => c.Pane.IsSuperDrop && Chosen(c) is { CanSend: true }, Menu = new MenuPlacement("File", 46), MenuHidden = c => !c.Pane.IsSuperDrop,
        });
        app.Commands.Add(new Command("superdrop.trust", 633, "Trust computer with Super Drop…", c =>
        {
            if (Chosen(c) is { } peer) SuperDropExchanges.For(c.Window.Services).StartTrust(peer.Id);
            return Task.CompletedTask;
        })
        {
            When = c => c.Pane.IsSuperDrop && Chosen(c) is { Trusted: false, Blocked: false },
            Menu = new MenuPlacement("File", 46), MenuHidden = c => !c.Pane.IsSuperDrop,
        });

        RegisterTestCommands(app);
    }

    private static SuperDropPeerView? Chosen(CommandContext c)
    {
        var service = SuperDropService.For(c.Window.Services);
        return service.Selected is { } id ? service.Peer(id) : null;
    }

    private static Task SendCommand(CommandContext c, bool folders) =>
        Chosen(c) is { } peer ? SuperDropSending.SendAsync(c.Window, peer, folders) : Task.CompletedTask;

    // ---- what a test cannot do with the real mouse, a notification or the real pickers

    private static void RegisterTestCommands(AppRegistry app)
    {
        // the newest question: Accept / Decline as a card, a toast or a test would
        app.TestCommands.Add(new TestCommandContribution("superdrop.test.accept", 20, (window, _) => Task.FromResult<object?>(Answer(window, SuperDropAnswer.Accept))));
        app.TestCommands.Add(new TestCommandContribution("superdrop.test.decline", 21, (window, _) => Task.FromResult<object?>(Answer(window, SuperDropAnswer.Decline))));
        app.TestCommands.Add(new TestCommandContribution("superdrop.test.pair-match", 22, (window, _) => Task.FromResult<object?>(Press(window, true))));
        app.TestCommands.Add(new TestCommandContribution("superdrop.test.pair-no-match", 23, (window, _) => Task.FromResult<object?>(Press(window, false))));
    }

    private static object Answer(WindowContext window, SuperDropAnswer answer)
    {
        var exchanges = SuperDropExchanges.For(window.Services);
        var newest = exchanges.OpenQuestions.LastOrDefault();
        return new { answered = newest is not null && exchanges.Answer(newest, answer, SuperDropAnswerRoute.Test) };
    }

    private static object Press(WindowContext window, bool ok)
    {
        var exchanges = SuperDropExchanges.For(window.Services);
        var open = exchanges.Engine?.Pairings.LastOrDefault(p => p.NeedsPress);
        if (open is null) return new { pressed = false };
        exchanges.Engine!.PairingPress(open.Id, ok);
        return new { pressed = true };
    }
}

/// <summary>Sending: picking what to send, handing it to the engine, and the cards on top of the map.</summary>
public static class SuperDropSending
{
    /// <summary>"Send Files…" / "Send folder…" of one computer. The refusal of a computer that cannot be reached is said, never silent.</summary>
    public static async Task SendAsync(WindowContext window, SuperDropPeerView peer, bool folders)
    {
        var exchanges = SuperDropExchanges.For(window.Services);
        if (!peer.CanSend) { await exchanges.ExplainRefusalAsync(window, peer); return; }
        var picked = await PickAsync(window, folders);
        if (picked.Count == 0) return;
        exchanges.Send(peer.Id, picked);
    }

    /// <summary>Sends already-chosen paths (a drop, a menu line): sendable files and folders only (§18.1).</summary>
    public static void SendPaths(WindowContext window, SuperDropPeerView peer, IReadOnlyList<string> paths, string via)
    {
        var exchanges = SuperDropExchanges.For(window.Services);
        var items = SuperDropSendable.Items(paths, Exists);
        exchanges.Ways.Add(via);
        if (!peer.CanSend || items.Count == 0) { _ = exchanges.ExplainRefusalAsync(window, peer, items.Count == 0); return; }
        exchanges.Send(peer.Id, items);
    }

    public static bool Exists(string path) => File.Exists(path) || Directory.Exists(path);

    /// <summary>The system's picker; under e2e the file <c>e2e-superdrop-pick.json</c> (<c>{"paths": […]}</c>, <c>{"path": …}</c>, <c>{"cancel": true}</c>), read once.</summary>
    public static async Task<IReadOnlyList<string>> PickAsync(WindowContext window, bool folders)
    {
        if (window.Services.Environment.IsE2E)
        {
            var file = Path.Combine(window.Services.Environment.UserData, "e2e-superdrop-pick.json");
            try
            {
                if (!File.Exists(file)) return [];
                using var document = JsonDocument.Parse(await File.ReadAllTextAsync(file));
                File.Delete(file);
                var root = document.RootElement;
                if (root.TryGetProperty("cancel", out var cancel) && cancel.ValueKind == JsonValueKind.True) return [];
                if (root.TryGetProperty("paths", out var list) && list.ValueKind == JsonValueKind.Array)
                    return list.EnumerateArray().Select(p => p.GetString()).OfType<string>().ToList();
                return root.TryGetProperty("path", out var one) && one.GetString() is { } single ? [single] : [];
            }
            catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return []; }
        }
        var handle = window.Host?.Handle ?? 0;
        if (folders)
        {
            var picker = new Windows.Storage.Pickers.FolderPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.Desktop };
            picker.FileTypeFilter.Add("*");
            WinRT.Interop.InitializeWithWindow.Initialize(picker, handle);
            return await picker.PickSingleFolderAsync() is { } folder ? [folder.Path] : [];
        }
        var files = new Windows.Storage.Pickers.FileOpenPicker { SuggestedStartLocation = Windows.Storage.Pickers.PickerLocationId.Desktop };
        files.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(files, handle);
        return (await files.PickMultipleFilesAsync()).Select(f => f.Path).ToList();
    }

    /// <summary>The questions at the top of the map, and the requests to trust this PC.</summary>
    public static FrameworkElement? Cards(WindowContext window)
    {
        var exchanges = SuperDropExchanges.For(window.Services);
        var questions = exchanges.OpenQuestions;
        var requests = exchanges.OpenPairingRequests;
        var strip = exchanges.ChooseStrip(window);
        var started = exchanges.OutgoingPairings;
        if (questions.Count + requests.Count + started.Count == 0 && strip is null) return null;
        // The same cards stay while the same questions wait: a card the map made anew at every render changed the map's size, which made it render again
        var key = string.Join("|", questions.Select(q => q.TransferId).Concat(requests.Select(r => "p" + r.Peer.Id.Text)).Concat(started.Select(r => "s" + r.Id))) + (strip is null ? "" : "|choose");
        if (cached.TryGetValue(window, out var have) && have.Key == key) return have.Stack;
        var stack = new StackPanel { Spacing = 8 };
        if (strip is not null) stack.Children.Add(strip);
        foreach (var question in questions) stack.Children.Add(new SuperDropQuestionCard(exchanges, question, SuperDropCardStyle.Map));
        foreach (var request in requests) stack.Children.Add(new SuperDropPairingCard(exchanges, request, SuperDropCardStyle.Map));
        foreach (var begun in started) stack.Children.Add(new SuperDropPairingStartedCard(exchanges, begun));
        cached.Remove(window);
        cached.Add(window, new CardsHolder(key, stack));
        return stack;
    }

    private sealed record CardsHolder(string Key, StackPanel Stack);
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<WindowContext, CardsHolder> cached = [];
}

/// <summary>What stands under a computer's picture on the map: the status of a send, its Cancel, a pairing's code and presses.</summary>
public static class SuperDropNodeStatus
{
    public static FrameworkElement? Create(SuperDropNodeContext context)
    {
        var exchanges = SuperDropExchanges.For(context.Window.Services);
        var engine = exchanges.Engine;
        if (engine is null) return null;
        var panel = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Center };
        var id = context.Peer.Id;
        var peer = SuperDropExchanges.Plain(context.Peer.Name);

        // the newest send to this computer (a finished one leaves when the next starts)
        if (engine.Outgoing.LastOrDefault(o => o.Peer.Id == id) is { } send)
        {
            var text = SendStatus(send, peer);
            var count = send.NamesChanged?.Count ?? 0;
            if (count > 0 && send.State == SuperDropOutgoingState.Sent) text = $"Sent · {count} {(count == 1 ? "name" : "names")} changed";
            var statusLine = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, HorizontalAlignment = HorizontalAlignment.Center };
            var statusText = Line(context, text, "superdrop.status:" + id.Text);
            statusLine.Children.Add(statusText);
            if (send.NamesChanged is { Count: > 0 } changed)
            {
                statusText.MaxWidth = SuperDropArrangement.NodeWidth - 40;
                var show = new HyperlinkButton { Content = "Show", Padding = new Thickness(2, 0, 2, 0), MinHeight = 0, FontSize = 11 };
                AutomationProperties.SetAutomationId(show, "superdrop.names.show:" + id.Text);
                show.Click += async (_, _) => await SuperDropNamesDialog.ShowAsync(context.Window, send, changed);
                statusLine.Children.Add(show);
            }
            panel.Children.Add(statusLine);
            if (send.State is SuperDropOutgoingState.Preparing or SuperDropOutgoingState.Waiting or SuperDropOutgoingState.Sending or SuperDropOutgoingState.Paused or SuperDropOutgoingState.NoContact)
            {
                var cancel = new Button { Content = "Cancel", Padding = new Thickness(10, 2, 10, 2) };
                AutomationProperties.SetAutomationId(cancel, "superdrop.cancel:" + id.Text);
                cancel.Click += (_, _) => exchanges.CancelTransfer(send.TransferId);
                panel.Children.Add(cancel);
            }
        }

        // a transfer from this computer that waits for it (the computer is grey, the words are the same as the row's)
        if (engine.Incoming.LastOrDefault(i => i.Peer.Id == id && i.State is SuperDropIncomingState.Paused or SuperDropIncomingState.NoContact) is { } waiting)
        {
            panel.Children.Add(Line(context, waiting.State == SuperDropIncomingState.NoContact ? $"No contact with {peer} for 24 hours" : $"Paused — waiting for {peer}", "superdrop.status:" + id.Text));
            var cancelIncoming = new Button { Content = "Cancel", Padding = new Thickness(10, 2, 10, 2) };
            AutomationProperties.SetAutomationId(cancelIncoming, "superdrop.cancel:" + id.Text);
            cancelIncoming.Click += (_, _) => exchanges.CancelTransfer(waiting.TransferId);
            panel.Children.Add(cancelIncoming);
        }

        // the pairing with this computer (§14.3): the code, the two buttons, the result
        if (exchanges.PairingWith(id) is { Code: { } code, Incoming: false })
            panel.Children.Add(Line(context, $"Code {code}: check it above", "superdrop.pair-code:" + id.Text)); // the buttons are in the card at the top of the map
        else if (exchanges.PairingNote(id) is { } note) panel.Children.Add(Line(context, note, "superdrop.pair-note:" + id.Text));
        return panel.Children.Count == 0 ? null : panel;
    }

    private static string SendStatus(SuperDropOutgoing send, string peer) => send.State switch
    {
        SuperDropOutgoingState.Preparing => "Preparing…",
        SuperDropOutgoingState.Waiting => send.QueuePosition > 0 ? "Waiting for the transfer before it…" : $"Waiting for {peer} to answer…",
        SuperDropOutgoingState.Sending => send.TotalBytes > 0 ? $"Sending… {Math.Clamp(100 * send.Bytes / send.TotalBytes, 0, 100)}%" : "Sending…",
        SuperDropOutgoingState.Paused => $"Paused — waiting for {peer}",
        SuperDropOutgoingState.NoContact => $"No contact with {peer} for 24 hours",
        _ => send.Sentence is { Length: > 0 } said ? said
            : send.Outcome is { } outcome ? SuperDropWireOutcomeText.ForSender(outcome, peer, send.TotalBytes)
            : send.State == SuperDropOutgoingState.Sent ? "Sent" : send.State.ToString(),
    };

    private static Button PairButton(SuperDropExchanges exchanges, SuperDropPairingInfo pairing, string text, bool ok, string id)
    {
        var button = new Button { Content = text, Padding = new Thickness(8, 2, 8, 2) };
        AutomationProperties.SetAutomationId(button, id);
        button.Click += (_, _) => exchanges.Engine?.PairingPress(pairing.Id, ok);
        return button;
    }

    private static TextBlock Line(SuperDropNodeContext context, string text, string id)
    {
        var shortText = text.StartsWith("Paused — waiting for ") ? "Paused: waiting for it" : text.StartsWith("No contact with ") ? "No contact for 24 hours" : text;
        var block = SuperDropLook.Text(context.Window.Root!, shortText, "CaptionTextBlockStyle", "TextFillColorSecondaryBrush");
        if (shortText != text) { AutomationProperties.SetName(block, text); ToolTipService.SetToolTip(block, text); } // the full sentence stays for the tooltip and the screen reader
        block.MaxWidth = SuperDropArrangement.NodeWidth; // nothing under a node is wider than the node: it would be clipped
        block.TextAlignment = TextAlignment.Center;
        block.FontSize = 11;
        AutomationProperties.SetAutomationId(block, id);
        return block;
    }
}

/// <summary>The send lane's members of <c>features.superdrop</c>: what the transfers, questions, pairings and the history are, as words and numbers.</summary>
internal static class SuperDropSendState
{
    public static IReadOnlyDictionary<string, object?> Describe(WindowContext window)
    {
        var exchanges = SuperDropExchanges.For(window.Services);
        var engine = exchanges.Engine;
        var service = SuperDropService.For(window.Services);
        object Names(SuperDropTransferBase t) => new { count = t.NamesChanged?.Count ?? 0, list = (t.NamesChanged?.Changes ?? []).Select(c => new { from = c.From, to = c.To }).ToList() };
        object Peer(SuperDropPeerRef p) => new { id = p.Id.Text, name = p.Name, os = p.Os };
        var incoming = (engine?.Incoming ?? []).Select(t => new
        {
            transferId = t.TransferId, from = Peer(t.Peer), name = SuperDropExchanges.LabelOf(t), size = t.Offer?.Size ?? t.TotalBytes, state = t.State.ToString().ToLowerInvariant(),
            bytes = t.Bytes, hasRoom = t.HasRoom, tooLargeLimit = t.TooLargeLimit, savedPath = t.SavedPaths.FirstOrDefault(), savedPaths = t.SavedPaths,
            items = t.Offer?.ItemCount, files = t.Offer?.Count, folders = t.Offer?.Folders, top = t.Offer?.Top,
            topNames = t.Offer is { } o ? SuperDropOfferText.TopNames(o).Select(n => n.Name).ToList() : [], links = t.Links, current = t.CurrentFile, filesDone = t.FilesDone,
            names = Names(t), trusted = t.PeerTrusted, sentence = t.Sentence, outcome = t.Outcome?.Kind.ToString().ToLowerInvariant(),
            question = new { phase = t.Question.Phase.ToString().ToLowerInvariant(), via = t.Question.Route?.ToString().ToLowerInvariant(), answered = t.Question.Answered?.ToString().ToLowerInvariant() },
            code = t.Pairing?.Code, acceptedWithoutAsking = t.AcceptedWithoutAsking, destination = t.DestinationFolder, macDataNote = t.MacDataNote,
            paused = t.State is SuperDropIncomingState.Paused or SuperDropIncomingState.NoContact, attempts = t.Attempts, contact = t.LastContact?.ToUnixTimeSeconds(),
            road = t.Road?.ToString().ToLowerInvariant(), lines = t.Lines,
        }).ToList();
        var outgoing = (engine?.Outgoing ?? []).Select(t => new
        {
            transferId = t.TransferId, to = Peer(t.Peer), name = SuperDropExchanges.LabelOf(t), size = t.Offer?.Size ?? t.TotalBytes, state = t.State.ToString().ToLowerInvariant(),
            bytes = t.Bytes, reason = t.Sentence, queued = t.QueuePosition, names = Names(t), links = t.Links, current = t.CurrentFile, filesDone = t.FilesDone,
            items = t.Offer?.ItemCount, files = t.Files, outcome = t.Outcome?.Kind.ToString().ToLowerInvariant(), tooLargeLimit = t.TooLargeLimit, waitSeconds = t.WaitSeconds,
            road = t.Road?.ToString().ToLowerInvariant(), lines = t.Lines, peakLines = t.PeakLines, sources = t.Sources, attempts = t.Attempts, trusted = t.PeerTrusted,
            paused = t.State is SuperDropOutgoingState.Paused or SuperDropOutgoingState.NoContact,
        }).ToList();
        var book = service.IsInUse ? service.Trust.Book() : null;
        var trust = new
        {
            trusted = book?.Trusted.Select(e => new { id = e.Id.Text, shortId = e.Id.Short, name = e.Name, acceptWithoutAsking = e.AcceptWithoutAsking }).ToList(),
            blocked = book?.Blocked.Select(e => new { id = e.Id.Text, shortId = e.Id.Short, name = e.Name }).ToList(),
            pairings = (engine?.Pairings ?? []).Select(p => new
            {
                id = p.Id, peer = p.Peer.Id.Text, alone = p.Alone, incoming = p.Incoming, code = p.Code, myPress = p.MyPress, peerPress = p.PeerPress,
                outcome = p.Result?.Kind.ToString().ToLowerInvariant(), needsPress = p.NeedsPress,
            }).ToList(),
            log = exchanges.PairingLog,
        };
        return new Dictionary<string, object?>
        {
            ["incoming"] = incoming,
            ["outgoing"] = outgoing,
            ["engine"] = new { present = engine is not null, port = engine is null ? 0 : SafePort(engine), notifier = exchanges.Notifier.Name, log = engine?.LogLines.TakeLast(25).ToList() },
            ["trust"] = trust,
            ["answers"] = exchanges.AnswerLog,
            ["counts"] = new { syncs = exchanges.Syncs, refreshes = SuperDropSeams.Version, cardLoads = SuperDropQuestionCard.Loads, cardRebuilds = SuperDropQuestionCard.Rebuilds },
            ["told"] = exchanges.Told,
            ["refusal"] = exchanges.LastRefusal,
            ["ways"] = exchanges.Ways,
            ["notifications"] = exchanges.NotificationState,
            ["why"] = SuperDropWhy.For(window.Services).State,
            ["connect"] = new { log = exchanges.ConnectLog, unreachable = exchanges.Unreachable },
            ["history"] = (exchanges.History?.Merged() ?? []).Select(e => new
            {
                id = e.Id, when = e.Date.ToUnixTimeSeconds(), direction = e.Direction.ToString().ToLowerInvariant(), outcome = e.Outcome.ToString().ToLowerInvariant(),
                peer = e.PeerName, peerId = e.PeerId, names = e.Names, size = e.Size, reason = e.Reason, paths = e.Paths, text = SuperDropHistoryText.Summary(e),
            }).ToList(),
            ["historyShown"] = exchanges.ShownFromHistory,
            ["choose"] = new { active = exchanges.Choosing is not null, files = exchanges.Choosing, drop = exchanges.DropTarget?.Text },
            ["questions"] = exchanges.OpenQuestions.Select(q => q.TransferId).ToList(),
        };
    }

    private static int SafePort(SuperDropEngine engine)
    {
        try { return engine.Port; } catch (NotImplementedException) { return 0; }
    }
}
