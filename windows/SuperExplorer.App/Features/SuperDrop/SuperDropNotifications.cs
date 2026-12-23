using System.Text.Json;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;
using SuperExplorer.App.Model;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>What the person said about notifications (settings name <c>superdrop-notifications</c>): the system's registration happens only after "Allow".</summary>
public sealed record SuperDropNotificationSettings(bool Allowed = false, bool Dismissed = false)
{
    public const string Name = "superdrop-notifications";

    public static SuperDropNotificationSettings Read(ISuperDropJsonFiles files)
    {
        try
        {
            if (files.Read(Name) is not { Length: > 0 } json) return new();
            using var doc = JsonDocument.Parse(json);
            bool Flag(string key) => doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.True;
            return new(Flag("allowed"), Flag("dismissed"));
        }
        catch (JsonException) { return new(); }
    }

    public void Write(ISuperDropJsonFiles files) => files.Write(Name, JsonSerializer.Serialize(new { allowed = Allowed, dismissed = Dismissed }));
}

/// <summary>One thing the notifier delivered (the test state, and the real notifier's bookkeeping).</summary>
public sealed record SuperDropDelivered(string Id, string Category, string Title, string Body, IReadOnlyList<string> Actions, string? Path);

/// <summary>
/// The Windows notifications of Super Drop (w_46): a question with Accept / Decline that is answered without opening the window, the arrival with Show,
/// the cancelled and failed. The system is asked (<c>Register</c>) only after the person pressed Allow; under e2e nothing real is ever posted.
/// </summary>
public abstract class SuperDropNotifierBase : ISuperDropNotifier
{
    protected readonly SuperDropExchanges Exchanges;
    protected SuperDropNotifierBase(SuperDropExchanges exchanges) => Exchanges = exchanges;

    public abstract string Name { get; }
    public abstract SuperDropNotificationAuthorization Authorization { get; }
    /// <summary>The person pressed Allow (the real notifier registers with the system now).</summary>
    public abstract void Allow();
    protected abstract void Post(SuperDropDelivered item, SuperDropNotificationContent content);
    public abstract void Remove(string transferId);

    public List<SuperDropDelivered> Delivered { get; } = [];
    public List<string> Removed { get; } = [];

    public void Question(SuperDropIncoming incoming, string? code)
    {
        if (Authorization != SuperDropNotificationAuthorization.Allowed) return;
        var peer = SuperDropExchanges.Plain(incoming.Peer.Name);
        var offer = incoming.Offer;
        var q = new SuperDropQuestionInfo(incoming.TransferId, incoming.Peer.Id.Text, peer, offer?.Name ?? "", offer?.Size ?? 0,
            Code: code ?? "", Trusted: incoming.PeerTrusted, Lookalike: incoming.Pairing?.LookalikeOf ?? "");
        var content = SuperDropNotificationContent.Question(q);
        if (offer is not null) content = content with { Title = SuperDropNotificationText.OneLine(SuperDropOfferText.Question(peer, offer), 120) };
        Deliver(content);
    }

    /// <summary>§16.7: "Accept without asking" says "Receiving 3 items from “OFFICE-PC”" (Show, Cancel) where a question would have been.</summary>
    public void Receiving(SuperDropIncoming incoming)
    {
        if (Authorization != SuperDropNotificationAuthorization.Allowed) return;
        var peer = SuperDropExchanges.Plain(incoming.Peer.Name);
        var offer = incoming.Offer;
        var what = offer is null ? "files" : offer.Count == 1 ? offer.Name : offer.Count + " items";
        Deliver(SuperDropNotificationContent.Receiving(peer, incoming.Peer.Id.Text, incoming.TransferId, what, "Accepted without asking"));
    }

    public void Outcome(SuperDropIncoming incoming, string title, string detail, string? showPath)
    {
        if (Authorization != SuperDropNotificationAuthorization.Allowed) return;
        var peer = incoming.Peer.Id.Text;
        var info = showPath is null ? new Dictionary<string, string> { ["peer"] = peer } : new Dictionary<string, string> { ["peer"] = peer, ["path"] = showPath };
        var category = showPath is null ? SuperDropNotificationCategory.Failed : SuperDropNotificationCategory.Received;
        Deliver(new SuperDropNotificationContent((showPath is null ? "failed." : "arrived.") + incoming.TransferId, category, peer, title, detail, info, false));
    }

    private void Deliver(SuperDropNotificationContent content)
    {
        var actions = SuperDropNotificationCategory.Actions(content.Category).Select(a => a.Title).ToList();
        var item = new SuperDropDelivered(content.Id, content.Category, content.Title, content.Body, actions, content.UserInfo.GetValueOrDefault("path"));
        Delivered.Add(item);
        Post(item, content);
    }
}

/// <summary>Under e2e: a stand-in that records what would have been posted. Its permission is <c>SE_SUPERDROP_NOTIFICATIONS</c> (allowed, denied, notdetermined).</summary>
public sealed class SuperDropFakeNotifier : SuperDropNotifierBase
{
    private SuperDropNotificationAuthorization authorization;
    public SuperDropFakeNotifier(SuperDropExchanges exchanges, string? setting) : base(exchanges) =>
        authorization = setting?.ToLowerInvariant() switch
        {
            "denied" => SuperDropNotificationAuthorization.Denied,
            "notdetermined" => SuperDropNotificationAuthorization.NotDetermined,
            _ => SuperDropNotificationAuthorization.Allowed,
        };

    public override string Name => "fake";
    public override SuperDropNotificationAuthorization Authorization => authorization;
    public int Requests { get; private set; }
    public override void Allow() { Requests++; if (authorization == SuperDropNotificationAuthorization.NotDetermined) authorization = SuperDropNotificationAuthorization.Allowed; }
    protected override void Post(SuperDropDelivered item, SuperDropNotificationContent content) { }
    public override void Remove(string transferId) => Removed.Add(transferId);
}

/// <summary>The real one: <c>AppNotificationManager</c>. Registered only after Allow; a toast carries the transfer's id and the action in its arguments.</summary>
public sealed class SuperDropToastNotifier : SuperDropNotifierBase
{
    private bool registered;
    public SuperDropToastNotifier(SuperDropExchanges exchanges, bool allowedBefore) : base(exchanges) { if (allowedBefore) Register(); }

    public override string Name => "toast";

    public override SuperDropNotificationAuthorization Authorization
    {
        get
        {
            if (!registered) return SuperDropNotificationAuthorization.NotDetermined;
            try { return AppNotificationManager.Default.Setting == AppNotificationSetting.Enabled ? SuperDropNotificationAuthorization.Allowed : SuperDropNotificationAuthorization.Denied; }
            catch (Exception) { return SuperDropNotificationAuthorization.Denied; }
        }
    }

    public override void Allow() => Register();

    /// <summary>The cold start of a toast registers first (the documented order), then reads the activation.</summary>
    public void RegisterNow() => Register();

    private void Register()
    {
        if (registered) return;
        try
        {
            AppNotificationManager.Default.NotificationInvoked += (_, args) =>
            {
                var arguments = args.Arguments.ToDictionary(p => p.Key, p => p.Value);
                Exchanges.ToastActivated(arguments);
            };
            AppNotificationManager.Default.Register();
            registered = true;
        }
        catch (Exception) { registered = false; }
    }

    protected override void Post(SuperDropDelivered item, SuperDropNotificationContent content)
    {
        try
        {
            var builder = new AppNotificationBuilder().AddText(content.Title).AddText(content.Body);
            foreach (var (key, value) in content.UserInfo) builder.AddArgument(key, value);
            builder.AddArgument("run", Exchanges.RunToken).AddArgument("id", content.Id).AddArgument("action", SuperDropNotificationCategory.Show);
            foreach (var action in SuperDropNotificationCategory.Actions(content.Category))
                builder.AddButton(new AppNotificationButton(action.Title).AddArgument("action", action.Id).AddArgument("id", content.Id).AddArgument("run", Exchanges.RunToken)
                    .AddArgument("transferID", content.UserInfo.GetValueOrDefault("transferID", "")).AddArgument("path", content.UserInfo.GetValueOrDefault("path", "")));
            var notification = builder.BuildNotification();
            notification.Tag = Tag(content.Id);
            notification.Group = "superdrop";
            AppNotificationManager.Default.Show(notification);
        }
        catch (Exception) { /* a toast that cannot be posted: the card and the transfers list still hold the question */ }
    }

    public override void Remove(string transferId)
    {
        if (!registered) return;
        try { _ = AppNotificationManager.Default.RemoveByTagAndGroupAsync(Tag(transferId), "superdrop"); } catch (Exception) { }
    }

    private static string Tag(string id) => id.Length > 60 ? id[..60] : id;
}

public sealed partial class SuperDropExchanges
{
    private SuperDropNotificationSettings notificationSettings = new();
    private ISuperDropJsonFiles? notificationFiles;
    public List<object> ToastLog { get; } = [];

    /// <summary>Called by the app at start (before the first question): the notifier of this run.</summary>
    internal void InstallNotifier()
    {
        notificationFiles = new SuperDropSettingsFiles(services.Environment.UserData);
        notificationSettings = SuperDropNotificationSettings.Read(notificationFiles);
        Notifier = IsE2E ? new SuperDropFakeNotifier(this, Env("SE_SUPERDROP_NOTIFICATIONS")) : new SuperDropToastNotifier(this, notificationSettings.Allowed);
    }

    public SuperDropNotificationAuthorization NotificationAuthorization => (Notifier as SuperDropNotifierBase)?.Authorization ?? SuperDropNotificationAuthorization.Denied;

    /// <summary>"Allow notifications" was pressed: the one place the system is asked.</summary>
    public void AllowNotifications()
    {
        (Notifier as SuperDropNotifierBase)?.Allow();
        notificationSettings = notificationSettings with { Allowed = true };
        if (notificationFiles is not null) notificationSettings.Write(notificationFiles);
        UpdateNotificationNotice();
    }

    public void UpdateNotificationNotice()
    {
        if (NotificationNotice() is { } notice) SuperDropSeams.Post(notice);
        else SuperDropSeams.Withdraw("superdrop.notifications-line");
    }

    public void DismissNotificationLine()
    {
        notificationSettings = notificationSettings with { Dismissed = true };
        if (notificationFiles is not null) notificationSettings.Write(notificationFiles);
        UpdateNotificationNotice();
    }

    /// <summary>The line under the map about notifications (never a surprise: only the button asks the system).</summary>
    public SuperDropNotice? NotificationNotice()
    {
        var line = SuperDropNotificationRules.Line(NotificationAuthorization, notificationSettings.Dismissed);
        return line switch
        {
            SuperDropNotificationLine.Allow => new SuperDropNotice("superdrop.notifications-line", 5, "Answer from anywhere: get a notification when someone sends you files.", "\uEA8F")
            {
                Buttons = [new SuperDropNoticeButton("superdrop.notifications-allow", "Allow notifications", AllowNotifications)], Dismiss = DismissNotificationLine,
            },
            SuperDropNotificationLine.Denied => new SuperDropNotice("superdrop.notifications-line", 5, "Notifications are off for Super Explorer, so questions wait here.", "\uEA8F")
            {
                Buttons = [new SuperDropNoticeButton("superdrop.notifications-open-settings", "Open notification settings", OpenNotificationSettings)], Dismiss = DismissNotificationLine,
            },
            _ => null,
        };
    }

    private void OpenNotificationSettings()
    {
        ToastLog.Add(new { settingsOpened = true });
        if (IsE2E) return;
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("ms-settings:notifications") { UseShellExecute = true }); } catch (Exception) { }
    }

    /// <summary>A toast with nothing we trust in it (or pressed on its body): the map comes forward, nothing is answered.</summary>
    private void OpenMapFromToast() { if (Front is { } window) _ = SuperDropActions.OpenAsync(window); }

    /// <summary>This run's random value: only a toast that carries it may answer a question or cancel a transfer (a toast outlives its run).</summary>
    public string RunToken { get; } = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(16));

    /// <summary>A button of a toast (or the toast itself) was pressed: the same answer the card gives, even with no window open. The rules are Core's <see cref="SuperDropToastArguments"/>.</summary>
    public void ToastActivated(IReadOnlyDictionary<string, string> arguments)
    {
        queue.TryEnqueue(() =>
        {
            var decision = SuperDropToastArguments.Decide(arguments, RunToken, path => History?.Merged().Any(e => e.Paths.Contains(path, StringComparer.OrdinalIgnoreCase)) == true);
            ToastLog.Add(new { action = arguments.GetValueOrDefault("action", ""), id = decision.TransferId, kind = decision.Kind.ToString() });
            switch (decision.Kind)
            {
                case SuperDropToastKind.Answer: Answer(decision.TransferId, decision.Answer, SuperDropAnswerRoute.Notification); break;
                case SuperDropToastKind.Cancel: engine?.Cancel(decision.TransferId); break;
                case SuperDropToastKind.Show: ShowInExplorer([decision.Path]); break;
                case SuperDropToastKind.OpenMap: OpenMapFromToast(); break;
            }
        });
    }

    /// <summary>
    /// A cold start from a toast, or a second copy's hand-over. What the Windows App SDK documents: the launch carries <c>----AppNotificationActivated:</c>;
    /// the app registers, then <c>AppInstance.GetCurrent().GetActivatedEventArgs()</c> has Kind AppNotification and the data is
    /// <c>AppNotificationActivatedEventArgs.Arguments</c> (an IDictionary). A second copy does that itself and hands the dictionary over as one
    /// <c>----SuperDropToast:</c> argument. UNPROVEN: never run against a real toast; when no arguments can be read nothing is guessed, the map just opens.
    /// </summary>
    public void ToastActivatedByLaunch(IReadOnlyList<string> launchArguments)
    {
        var arguments = SuperDropToastArguments.Decode(launchArguments) ?? SuperDropToastLaunch.ReadActivatedArguments(() => (Notifier as SuperDropToastNotifier)?.RegisterNow());
        ToastActivated(arguments ?? new Dictionary<string, string>());
    }

    public object NotificationState => new
    {
        name = Notifier.Name, authorization = NotificationAuthorization.ToString().ToLowerInvariant(), line = SuperDropNotificationRules.Line(NotificationAuthorization, notificationSettings.Dismissed).ToString().ToLowerInvariant(),
        dismissed = notificationSettings.Dismissed, allowed = notificationSettings.Allowed, toasts = ToastLog,
        delivered = (Notifier as SuperDropNotifierBase)?.Delivered.Select(d => new { id = d.Id, category = d.Category, title = d.Title, body = d.Body, actions = d.Actions, path = d.Path }).ToList(),
        removed = (Notifier as SuperDropNotifierBase)?.Removed,
        requests = (Notifier as SuperDropFakeNotifier)?.Requests,
    };
}

/// <summary>
/// A launch that carries <c>----AppNotificationActivated:</c> (what Windows starts the app with when a toast is pressed and no copy runs, or what a second copy
/// hands over): it is held here, off the UI thread, until the exchanges of the running app take it.
/// </summary>
public static class SuperDropToastLaunch
{
    public const string Marker = "----AppNotificationActivated:";
    private static readonly List<IReadOnlyList<string>> Waiting = [];

    /// <summary>
    /// The documented read of what a toast started this copy with. UNPROVEN: needs a real toast. Null when this copy was not started by one or the
    /// platform says nothing; <paramref name="register"/> runs first (registration must precede the read).
    /// </summary>
    public static IReadOnlyDictionary<string, string>? ReadActivatedArguments(Action? register = null)
    {
        try
        {
            register?.Invoke();
            var activated = Microsoft.Windows.AppLifecycle.AppInstance.GetCurrent().GetActivatedEventArgs();
            if (activated.Kind != Microsoft.Windows.AppLifecycle.ExtendedActivationKind.AppNotification) return null;
            return ((Microsoft.Windows.AppNotifications.AppNotificationActivatedEventArgs)activated.Data).Arguments.ToDictionary(p => p.Key, p => p.Value);
        }
        catch (Exception) { return null; }
    }

    /// <summary>True when these arguments were a toast's (they are kept for the exchanges, and are not folders to open).</summary>
    public static bool Note(IReadOnlyList<string> arguments)
    {
        if (!arguments.Any(a => a.StartsWith(Marker, StringComparison.Ordinal) || a.StartsWith(SuperDropToastArguments.HandOverMarker, StringComparison.Ordinal))) return false;
        lock (Waiting) Waiting.Add(arguments.ToList());
        Arrived?.Invoke();
        return true;
    }

    /// <summary>One was noted (on any thread).</summary>
    public static event Action? Arrived;

    public static IReadOnlyList<IReadOnlyList<string>> Take()
    {
        lock (Waiting) { var all = Waiting.ToList(); Waiting.Clear(); return all; }
    }
}
