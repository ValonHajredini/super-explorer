using Microsoft.UI.Dispatching;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Model;
using SuperExplorer.App.Services;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Radio;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>The identity key as the radio rules use it (sign, agree): over the key the service already holds.</summary>
internal sealed class SuperDropIdentityKey(SuperDropIdentity identity) : ISuperDropIdentityKey
{
    public byte[] PublicKey => identity.PublicKey;
    public byte[] Sign(ReadOnlySpan<byte> data) => identity.Sign(data);
    public byte[] Agree(ReadOnlySpan<byte> peerPublicKey) => identity.AgreeRawX(peerPublicKey);
}

/// <summary>
/// One share (rule book §21), from either side: a Bluetooth link carries the sealed channel, <see cref="SuperDropShareMachine"/> decides what happens and in which order.
/// <b>The password is in memory only as long as the machine needs it and is never written, logged or put in a test's state.</b>
/// </summary>
public sealed class SuperDropShareSession
{
    private static readonly SuperDropId Unknown = SuperDropId.FromBytes(new byte[20])!;
    public const int HandshakeMilliseconds = 10_000;

    private readonly SuperDropShareCenter center;
    private SuperDropShareMachine? machine;
    private SuperDropShareChannel? channel;
    private ISuperDropRadioLink? link;
    private CancellationTokenSource? timers;
    private readonly DispatcherQueue queue;

    public string Id { get; } = Guid.NewGuid().ToString("N")[..8];
    public SuperDropShareMachine.Roles Role { get; }
    public SuperDropId PeerId { get; private set; } = Unknown;
    public string PeerName { get; private set; } = "";
    public SuperDropWifiOffer? Offer { get; private set; }
    public string? Code { get; private set; }
    public bool? MyPress { get; private set; }
    public SuperDropShareOutcome? Outcome { get; private set; }
    public SuperDropShareMachine.Phases Phase { get; private set; } = SuperDropShareMachine.Phases.Idle;
    public bool Established { get; private set; }
    public string Note { get; private set; } = "";
    public bool SecretArrived { get; private set; }
    public bool Dismissed { get; private set; }
    public bool LocationPending { get; private set; }
    public bool LocationRefused { get; private set; }
    public int ShownCount { get; set; }

    internal SuperDropShareSession(SuperDropShareCenter center, DispatcherQueue queue, SuperDropShareMachine.Roles role)
    {
        this.center = center;
        this.queue = queue;
        Role = role;
    }

    // ---- making one

    /// <summary>The sharer: the offer and the secret the person confirmed. Nothing travels until <see cref="StartSharer"/>.</summary>
    internal void Sharing(SuperDropWifiOffer offer, SuperDropWifiSecret secret, SuperDropId peer, string name, SuperDropId me)
    {
        PeerId = peer;
        PeerName = name;
        Offer = offer;
        machine = new SuperDropShareMachine(offer, secret, me, peer);
    }

    internal void Joining(ISuperDropRadioLink incoming) => link = incoming;

    internal void StartSharer(ISuperDropRadioLink opened, ISuperDropIdentityKey identity)
    {
        link = opened;
        channel = new SuperDropShareChannel(identity, PeerId);
        Wire(opened);
        Arm();
        try { foreach (var frame in channel.Start()) opened.Send(frame); }
        catch (Exception) { Broken(); }
    }

    internal void StartJoiner(ISuperDropIdentityKey identity)
    {
        if (link is null) return;
        channel = new SuperDropShareChannel(identity, id => { var book = center.Trust(); return book.IsTrusted(id) && !book.IsBlocked(id); });
        Wire(link);
        Arm();
    }

    private void Wire(ISuperDropRadioLink l)
    {
        l.OnData = bytes => queue.TryEnqueue(() => Received(bytes));
        l.OnClosed = () => queue.TryEnqueue(Broken);
    }

    private void Arm()
    {
        timers = new CancellationTokenSource();
        var token = timers.Token;
        var pairing = center.PairingMilliseconds();
        var handshake = center.HandshakeMilliseconds();
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(handshake, token).ConfigureAwait(false);
                queue.TryEnqueue(() => { if (!Established && Outcome is null) { center.NoteHandshakeTimeout(); Broken(); } });
                await Task.Delay(Math.Max(0, pairing - handshake), token).ConfigureAwait(false);
                queue.TryEnqueue(TimedOut);
            }
            catch (OperationCanceledException) { }
        });
    }

    private void Received(byte[] bytes)
    {
        if (Outcome is not null || channel is null) return;
        try
        {
            var result = channel.Receive(bytes);
            foreach (var frame in result.Frames) link?.Send(frame);
            if (result.Established is { } who) BecameEstablished(who);
            foreach (var plain in result.Plain)
            {
                if (SuperDropShareMessages.Decode(plain) is { } message) Feed(new SuperDropShareEvent.Received(message));
                else Broken();
            }
        }
        catch (Exception) { Broken(); }
    }

    private void BecameEstablished(SuperDropId who)
    {
        Established = true;
        PeerId = who;
        PeerName = center.NameOf(who);
        if (Role == SuperDropShareMachine.Roles.Sharer) { Feed(new SuperDropShareEvent.Start()); return; }
        if (center.MyId() is not { } me) { Broken(); return; }
        machine = new SuperDropShareMachine(me, who);
        center.JoinerEstablished(this);
    }

    // ---- the machine

    private void Feed(SuperDropShareEvent @event)
    {
        if (machine is null) return;
        var actions = machine.Handle(@event);
        Phase = machine.Phase;
        Apply(actions);
    }

    private void Apply(IReadOnlyList<SuperDropShareAction> actions)
    {
        foreach (var action in actions)
            switch (action)
            {
                case SuperDropShareAction.Send send: Transmit(send.Message); break;
                case SuperDropShareAction.ShowOffer shown: Offer = shown.Offer; break;
                case SuperDropShareAction.ShowCode code: Code = code.Text; center.CodeShown(this); break;
                case SuperDropShareAction.Join join: JoinNow(join.Payload); break;
                case SuperDropShareAction.Finish finish: Finish(finish.Outcome); break;
            }
        center.Changed();
    }

    private void Transmit(SuperDropSharePlain message)
    {
        if (channel is null || link is null) return;
        if (Role == SuperDropShareMachine.Roles.Sharer && message is SuperDropSharePlain.Pair { Value: SharePairMessage.Open open } && center.ConsumeCorruption())
        {
            // e2e only: the nonce that opens the commitment is not the one committed to, so the codes cannot agree (the "wrong code" seam)
            message = new SuperDropSharePlain.Pair(new SharePairMessage.Open((open.Hex.StartsWith('0') ? "1" : "0") + open.Hex[1..]));
        }
        var bytes = SuperDropShareMessages.Encode(message);
        try { link.Send(channel.Send(bytes)); }
        catch (Exception) { Broken(); }
        finally { Array.Clear(bytes); }
    }

    private void JoinNow(SuperDropWifiPayload payload)
    {
        SecretArrived = true;
        var platform = center.Platform();
        _ = Task.Run(async () =>
        {
            var failure = await platform.JoinAsync(payload.Offer.Ssid, payload.Offer.Security, payload.Secret).ConfigureAwait(false);
            payload.Secret.Wipe();
            queue.TryEnqueue(() =>
            {
                if (failure is not null && platform.LocationState != SuperDropLocationState.Allowed) LocationRefused = true;
                Feed(new SuperDropShareEvent.JoinResult(failure));
            });
        });
    }

    private void Finish(SuperDropShareOutcome result)
    {
        if (Outcome is not null) return;
        Outcome = result;
        timers?.Cancel();
        center.Finished(this);
        var l = link;   // the last frame (the joiner's "joined") is on its way: the link is closed a moment after
        _ = Task.Run(async () => { await Task.Delay(600).ConfigureAwait(false); l?.Close(); });
    }

    internal void Broken()
    {
        if (Outcome is not null) return;
        if (machine is null)
        {
            timers?.Cancel();
            link?.Close();
            Outcome = SuperDropShareOutcome.NotSent(SuperDropShareOutcome.NotSentReason.ChannelBroken);
            center.Finished(this);
            return;
        }
        Feed(new SuperDropShareEvent.Closed());
    }

    private void TimedOut() { if (machine is null) Broken(); else Feed(new SuperDropShareEvent.Timeout()); }

    internal void LinkUnavailable(string text)
    {
        Note = text;
        Outcome = SuperDropShareOutcome.NotSent(SuperDropShareOutcome.NotSentReason.ChannelBroken);
        timers?.Cancel();
        center.Finished(this);
    }

    // ---- what the person does

    public bool NeedsPress => Outcome is null && Code is not null && MyPress is null && Phase == SuperDropShareMachine.Phases.Pairing;
    public bool WaitsForThem => Outcome is null && MyPress == true && Phase == SuperDropShareMachine.Phases.Pairing;
    public bool IsActive => Outcome is null;
    public bool PasswordSent => Outcome?.PasswordSent ?? (Role == SuperDropShareMachine.Roles.Sharer ? machine?.PasswordWritten ?? false : SecretArrived);
    public string Ssid => Offer?.Ssid ?? "";

    /// <summary>"They match" / "Join" (true) or "They don't match" / "Not now" (false): this side's press of §21.6.</summary>
    public async void Press(bool ok)
    {
        if ((!NeedsPress && !LocationPending) || Outcome is not null) return;
        if (ok && Role == SuperDropShareMachine.Roles.Joiner && !LocationPending && center.Platform().LocationState == SuperDropLocationState.NotDetermined)
        {
            LocationPending = true;   // the reason first, the system's question only after "Continue"
            center.Changed();
            return;
        }
        LocationPending = false;
        MyPress = ok;
        Feed(new SuperDropShareEvent.Press(ok));
        await Task.CompletedTask;
    }

    public async Task ContinueAfterLocationReasonAsync()
    {
        if (!LocationPending || Outcome is not null) return;
        await center.Platform().RequestLocationAsync();
        if (Outcome is not null || !LocationPending) return;
        LocationPending = false;
        MyPress = true;
        Feed(new SuperDropShareEvent.Press(true));
    }

    public void Cancel()
    {
        if (Outcome is not null) return;
        if (Phase == SuperDropShareMachine.Phases.Pairing && Code is not null && MyPress is null) { Press(false); return; }
        if (machine is null || machine.Phase == SuperDropShareMachine.Phases.Idle)
        {
            Note = "";
            Outcome = SuperDropShareOutcome.NotSent(SuperDropShareOutcome.NotSentReason.DeclinedByMe);
            timers?.Cancel();
            link?.Close();
            center.Finished(this);
        }
        else { Feed(new SuperDropShareEvent.Closed()); link?.Close(); }
    }

    public void Dismiss() { Dismissed = true; center.Changed(); }

    /// <summary>What the card says once it is over (§21.9). Never a password.</summary>
    public string Message
    {
        get
        {
            var name = PeerName;
            if (Outcome is not { } o) return "";
            switch (o.Kind)
            {
                case SuperDropShareOutcome.OutcomeKind.Joined:
                    return Role == SuperDropShareMachine.Roles.Sharer ? SuperDropShareText.SharedLine(Ssid, name)
                        : SuperDropShareText.JoinedLine(Ssid) + (Offer?.Portal == true ? " " + SuperDropShareText.PortalAfterJoin : "");
                case SuperDropShareOutcome.OutcomeKind.NotSent:
                    return Note.Length == 0 ? SuperDropShareText.NotSent : SuperDropShareText.NotSent + " " + Note;
                case SuperDropShareOutcome.OutcomeKind.JoinFailed:
                    if (Role == SuperDropShareMachine.Roles.Sharer) return SuperDropShareText.SharerJoinFailure(o.Failure!.Value, Ssid, name);
                    var words = SuperDropShareText.JoinFailure(o.Failure!.Value, Ssid);
                    return LocationRefused && o.Failure is SuperDropWifiJoinFailure.NotFound or SuperDropWifiJoinFailure.Failed ? words + " " + SuperDropShareText.JoinerLocationRefused : words;
                default:
                    return SuperDropShareText.SentUnconfirmed(name);
            }
        }
    }

    public string OutcomeText => Outcome is not { } o ? "active" : o.Kind switch
    {
        SuperDropShareOutcome.OutcomeKind.Joined => "joined",
        SuperDropShareOutcome.OutcomeKind.NotSent => "notSent:" + o.Reason.ToString()!.ToLowerInvariant(),
        SuperDropShareOutcome.OutcomeKind.JoinFailed => "joinFailed:" + o.Failure!.Value.Word(),
        _ => "sentUnconfirmed",
    };
}

/// <summary>
/// NB14 (§21): share this PC's Wi-Fi with a trusted computer on another network, next to this one. The sheet asks for the password, the pairing's code is compared on both screens,
/// and only then does the password travel, sealed, over a Bluetooth link. Nothing here exists before the Bluetooth switch is on (the links need the radio).
/// </summary>
public sealed class SuperDropShareCenter
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<AppServices, SuperDropShareCenter> All = [];
    public static SuperDropShareCenter For(AppServices services) => All.GetValue(services, s => new SuperDropShareCenter(s));

    private readonly AppServices services;
    private readonly SuperDropService service;
    private readonly SuperDropBluetoothCenter bluetooth;
    private readonly DispatcherQueue queue;
    private ISuperDropWifiPlatform? platform;
    private ISuperDropWifiRemember? remember;
    private readonly List<SuperDropShareSession> sessions = [];
    private bool corruptNext;
    private int sheetsShown, refusedLinks, handshakeTimeouts, locationAsks;
    private readonly bool e2e;

    private SuperDropShareCenter(AppServices services)
    {
        this.services = services;
        service = SuperDropService.For(services);
        bluetooth = SuperDropBluetoothCenter.For(services);
        queue = DispatcherQueue.GetForCurrentThread();
        e2e = services.Environment.IsE2E;
        SuperDropNearLinks.Add(bluetooth, SuperDropLinkKind.Share, Incoming);
        bluetooth.Teardown += () => { foreach (var s in sessions.Where(s => s.IsActive).ToList()) s.Broken(); };
    }

    public IReadOnlyList<SuperDropShareSession> Sessions => sessions;
    public ShareSheetState? Sheet { get; private set; }

    internal SuperDropTrustBook Trust() => service.Trust.Book();
    internal SuperDropId? MyId() => service.MyId;
    internal string NameOf(SuperDropId id) => service.Peers.FirstOrDefault(p => p.Id == id)?.Name ?? $"Computer {id.Short}";
    internal ISuperDropWifiPlatform Platform() => platform ??= SuperDropRadios.CreateWifi(Env, services.Environment.UserData);
    internal ISuperDropWifiRemember Remember() => remember ??= SuperDropRadios.CreateRemember(Env, services.Environment.UserData);
    private string? Env(string name) => e2e ? Environment.GetEnvironmentVariable(name) : null;
    internal int PairingMilliseconds() => int.TryParse(Env("SE_SUPERDROP_PAIRING_MS"), out var ms) ? ms : SuperDropPairCode.TimeoutSeconds * 1000;
    internal int HandshakeMilliseconds() => int.TryParse(Env("SE_SUPERDROP_SHARE_HANDSHAKE_MS"), out var ms) ? ms : SuperDropShareSession.HandshakeMilliseconds;
    internal void NoteHandshakeTimeout() => handshakeTimeouts++;
    internal bool ConsumeCorruption() { var was = corruptNext; corruptNext = false; return was; }
    public void CorruptNextNonce() => corruptNext = true;

    public void Changed() => SuperDropSeams.Refresh();

    /// <summary>Trusted, not blocked, shown "On another network", and no share open with it (§21.2).</summary>
    public bool CanShare(SuperDropPeerView peer) => peer.Trusted && !peer.Blocked && peer.AnotherNetwork && bluetooth.Enabled
        && !sessions.Any(s => s.IsActive && s.PeerId == peer.Id) && Sheet?.Peer.Id != peer.Id;

    // ---- the sharer's sheet

    public void OpenSheet(SuperDropPeerView peer)
    {
        if (!CanShare(peer)) return;
        var state = new ShareSheetState(peer);
        var platform = Platform();
        state.NeedsLocationReason = platform.LocationState == SuperDropLocationState.NotDetermined;
        if (!state.NeedsLocationReason) state.Fill(platform);
        Sheet = state;
        sheetsShown++;
        Changed();
    }

    public async Task ContinueSheetAsync()
    {
        if (Sheet is not { NeedsLocationReason: true } sheet) return;
        locationAsks++;
        await Platform().RequestLocationAsync();
        sheet.NeedsLocationReason = false;
        sheet.Fill(Platform());
        Changed();
    }

    public void CancelSheet() { Sheet = null; Changed(); }

    /// <summary>"Share": the typed password, checked for its shape, starts the share. A problem is a sentence under the fields; nothing leaves.</summary>
    public async Task ShareAsync(string ssid, string password, SuperDropWifiSecurity security, bool portal, bool rememberIt)
    {
        if (Sheet is not { } sheet || service.MyId is not { } me) return;
        if (SuperDropShareRules.SsidIssue(ssid) is { } s) { sheet.Problem = SuperDropShareText.SsidProblemText(s); Changed(); return; }
        if (security == SuperDropWifiSecurity.Personal && SuperDropShareRules.PasswordIssue(password) is { } p) { sheet.Problem = SuperDropShareText.PasswordProblemText(p); Changed(); return; }
        var secret = new SuperDropWifiSecret(security == SuperDropWifiSecurity.Personal ? password : "");
        if (rememberIt && Remember().Available && security == SuperDropWifiSecurity.Personal) Remember().Save(ssid, secret);
        var peer = sheet.Peer;
        Sheet = null;
        var session = new SuperDropShareSession(this, queue, SuperDropShareMachine.Roles.Sharer);
        session.Sharing(new SuperDropWifiOffer(ssid, security, portal), secret, peer.Id, peer.Name, me);
        sessions.Add(session);
        Changed();
        if (service.Identity is not { } identity) { session.LinkUnavailable(""); return; }
        var link = await bluetooth.OpenLinkAsync(peer.Id);
        if (link is null) { session.LinkUnavailable(SuperDropShareText.CouldNotOpen(peer.Name)); return; }
        session.StartSharer(link, new SuperDropIdentityKey(identity));
        Changed();
    }

    // ---- the joiner

    private bool Incoming(ISuperDropRadioLink link)
    {
        if (!bluetooth.SharingAllowed || service.Identity is not { } identity) { link.Close(); return true; }
        if (sessions.Any(s => s.Role == SuperDropShareMachine.Roles.Joiner && s.IsActive)) { refusedLinks++; link.Close(); return true; }
        var session = new SuperDropShareSession(this, queue, SuperDropShareMachine.Roles.Joiner);
        session.Joining(link);
        sessions.Add(session);
        session.StartJoiner(new SuperDropIdentityKey(identity));
        return true;
    }

    internal void JoinerEstablished(SuperDropShareSession session) => Changed();
    internal void CodeShown(SuperDropShareSession session) => Changed();

    internal void Finished(SuperDropShareSession session)
    {
        Changed();
        // a finished card stays until dismissed; at most 8 are kept
        while (sessions.Count > 8 && sessions.FirstOrDefault(s => !s.IsActive) is { } old) sessions.Remove(old);
    }

    // ---- test state (never a password)

    public object TestState()
    {
        var platform = this.platform as SuperDropFolderWifi;
        var list = sessions.Select(s => new
        {
            id = s.Id, role = s.Role.ToString().ToLowerInvariant(), peer = s.PeerName, peerID = s.PeerId.Text, ssid = s.Ssid, security = s.Offer?.Security.ToString().ToLowerInvariant() ?? "",
            portal = s.Offer?.Portal ?? false, code = s.Code ?? "", myPress = s.MyPress is { } m ? m.ToString().ToLowerInvariant() : "", phase = s.Phase.ToString().ToLowerInvariant(),
            outcome = s.OutcomeText, passwordSent = s.PasswordSent, message = s.Message, needsPress = s.NeedsPress, established = s.Established, dismissed = s.Dismissed,
            locationPending = s.LocationPending,
        }).ToList();
        return new
        {
            sessions = list, sheetsShown, refusedLinks, handshakeTimeouts, locationAsks, corruptsNonce = corruptNext,
            sheet = Sheet is { } sh ? new { peer = sh.Peer.Name, location = sh.NeedsLocationReason, ssid = sh.Ssid, kind = sh.Kind.ToString().ToLowerInvariant(), problem = sh.Problem ?? "", refused = sh.Refusal ?? "" } : null,
            platform = new { name = this.platform?.Name ?? "none", location = this.platform?.LocationState.ToString().ToLowerInvariant() ?? "unasked", joinRequests = platform?.JoinRequests ?? 0, joined = platform?.Joined.ToList() ?? [], failures = platform?.Failures.ToList() ?? [] },
            keychain = new { name = remember?.Name ?? "none", available = remember?.Available ?? false, names = remember?.Names().ToList() ?? [] },
        };
    }
}

/// <summary>What the sharer's sheet is showing (the typed password is never kept here: the view hands it over when the person presses Share).</summary>
public sealed class ShareSheetState(SuperDropPeerView peer)
{
    public SuperDropPeerView Peer { get; } = peer;
    public bool NeedsLocationReason { get; set; }
    public string Ssid { get; set; } = "";
    public SuperDropWifiKind Kind { get; set; } = SuperDropWifiKind.Unknown;
    public string? Problem { get; set; }
    public string? Refusal { get; set; }
    internal object? View { get; set; }
    internal string? Signature { get; set; }
    internal Microsoft.UI.Xaml.Controls.TextBlock? ProblemBlock { get; set; }

    public void Fill(ISuperDropWifiPlatform platform)
    {
        var current = platform.Current();
        Ssid = current?.Ssid ?? "";
        Kind = current?.Kind ?? SuperDropWifiKind.Unknown;
        Refusal = SuperDropShareRules.PlanFor(Kind) is SuperDropShareRules.Plan.Refuse r
            ? (r.Kind == SuperDropWifiKind.Enterprise ? SuperDropShareText.Enterprise : SuperDropShareText.Unsupported) : null;
    }
}
