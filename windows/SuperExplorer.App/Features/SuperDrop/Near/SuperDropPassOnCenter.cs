using System.Text.Json;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Services;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

public static class SuperDropPassOnFeature
{
    public static void Register(AppRegistry app)
    {
        SuperDropSeams.TopCards.Add(new SuperDropCardContribution("superdrop.passon", 30, window => SuperDropPassOnCards.Cards(window)));
        app.TestCommands.Add(new TestCommandContribution("superdrop.e2e-passon-help", 97, (window, request) =>
        {
            SuperDropPassOnCenter.For(window.Services).SetHelp(request.TryGetProperty("on", out var on) && on.ValueKind == JsonValueKind.True);
            return Task.FromResult<object?>("done");
        }));
        app.TestCommands.Add(new TestCommandContribution("superdrop.e2e-passon-ticket", 98, (window, request) =>
        {
            SuperDropPassOnCenter.For(window.Services).ProbeTicket(request.TryGetProperty("mode", out var m) ? m.GetString() ?? "" : "");
            return Task.FromResult<object?>("done");
        }));
    }
}

/// <summary>
/// NB16 (§23), the part that carries: computers with Bluetooth on pass small "who is near" messages on, so a computer out of reach is seen through another ("Reached through NAME")
/// and the layout learns its distance. <b>Only a computer this PC trusts is ever drawn</b>: a far token that resolves to nobody is counted and nothing more. Files never travel here.
/// <para><b>Not built (switched off, <see cref="ExchangeAvailable"/>):</b> sealed questions and answers, tickets and relaying envelopes. A question cannot yet be
/// asked of a far computer, and an envelope that arrives is counted and dropped (never opened, never passed on). The offer's <c>tkt</c> needs the wire lane's offer message and
/// receiver machine to carry a ticket; see windows\README.md.</para>
/// </summary>
public sealed partial class SuperDropPassOnCenter
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<AppServices, SuperDropPassOnCenter> All = [];
    public static SuperDropPassOnCenter For(AppServices services) => All.GetValue(services, s => new SuperDropPassOnCenter(s));

    /// <summary>The sealed question / answer / ticket exchange (§23.5-§23.9). Off: see the class comment.</summary>
    public const bool ExchangeAvailable = true;

    private readonly AppServices services;
    private readonly SuperDropService service;
    private readonly SuperDropBluetoothCenter bluetooth;
    private readonly SuperDropSettingsFiles files;
    private readonly SuperDropFarBook far = new();
    private SuperDropPassOnSettings stored;
    private double lastSent;
    private readonly HashSet<string> sending = [];
    private int nearHeard, nearSent, nearRefused, envelopesHeard, strangersFar, linksOpened;
    private IReadOnlyDictionary<SuperDropId, (string Relay, int Steps)> reached = new Dictionary<SuperDropId, (string, int)>();

    private SuperDropPassOnCenter(AppServices services)
    {
        this.services = services;
        service = SuperDropService.For(services);
        bluetooth = SuperDropBluetoothCenter.For(services);
        files = new SuperDropSettingsFiles(services.Environment.UserData);
        stored = Read();
        SuperDropNearLinks.AddPassOn(bluetooth, (bytes, isNear) => Take(bytes, isNear));
        bluetooth.Ticked += Tick;
        bluetooth.Teardown += Teardown;
        bluetooth.ExtraEdges = EdgesFor;
        service.Changed += () => { if (bluetooth.Enabled) Reconcile(); };
    }

    private SuperDropPassOnSettings Read()
    {
        try
        {
            if (files.Read(SuperDropPassOnSettings.Namespace) is { Length: > 0 } json)
            {
                using var doc = JsonDocument.Parse(json);
                if (doc.RootElement.ValueKind == JsonValueKind.Object && doc.RootElement.TryGetProperty("help", out var h) && h.ValueKind is JsonValueKind.True or JsonValueKind.False)
                    return new SuperDropPassOnSettings(h.GetBoolean());
            }
        }
        catch (JsonException) { }
        return new SuperDropPassOnSettings();
    }

    /// <summary>"Help pass signals on" (§23.11). The Mac's default is on only when both background switches are on; this lane has no helper yet, so the default is off.</summary>
    public bool Help => SuperDropPassOnSwitch.HelpOn(stored, false);
    public bool HelpStored => stored.Help is not null;

    public void SetHelp(bool on)
    {
        stored = new SuperDropPassOnSettings(on);
        files.Write(SuperDropPassOnSettings.Namespace, JsonSerializer.Serialize(new { help = on }));
        if (!on) lastSent = 0;
        service.NearChanged();
    }

    /// <summary>Passing is for others: only with the switch on, a radio that advertises (not Nobody, §16).</summary>
    private bool Passing => Help && bluetooth.Enabled && bluetooth.Advertising && service.Visibility != SuperDropVisibility.Nobody;

    private void Teardown()
    {
        reached = new Dictionary<SuperDropId, (string, int)>();
        service.Near.Via = reached;
        sending.Clear();
        TeardownExchange();
        service.NearChanged();
    }

    // ---- hearing

    private void Take(byte[] bytes, bool isNear)
    {
        if (!bluetooth.Enabled) return;
        if (!isNear) { Heard(bytes); return; }
        if (SuperDropWhoIsNear.Parse(bytes) is null) { nearRefused++; return; }
        nearHeard++;
        far.Add(bytes, DateTimeOffset.UtcNow);
        bluetooth.FarChanged();
        Reconcile();
    }

    private string? Resolve(string tokenHex)
    {
        if (bluetooth.OwnTokenSet().Contains(tokenHex)) return service.MyId?.Text;
        return bluetooth.ResolveToken(tokenHex);
    }

    private IReadOnlyList<(string A, string B, double Metres, double Factor)> EdgesFor(string me) =>
        far.Edges(DateTimeOffset.UtcNow, Resolve).Select(e => (e.A, e.B, e.Metres, e.Factor)).ToList();

    private bool reconciling;
    private IReadOnlyDictionary<SuperDropId, (byte[] Token, int Steps)> reachedTokens = new Dictionary<SuperDropId, (byte[], int)>();

    private void Reconcile()
    {
        if (reconciling) return;   // the map changing because of this is not a reason to look again
        reconciling = true;
        try { ReconcileNow(); } finally { reconciling = false; }
    }

    private void ReconcileNow()
    {
        var now = DateTimeOffset.UtcNow;
        far.Expire(now);
        var heard = bluetooth.HeardTokens;
        var mine = bluetooth.OwnTokenSet();
        var trust = service.Trust.Book();
        var next = new Dictionary<SuperDropId, (string Relay, int Steps)>();
        var tokens = new Dictionary<SuperDropId, (byte[] Token, int Steps)>();
        var strangers = 0;
        var onNetwork = service.Peers.Where(p => !p.Offline).Select(p => p.Id).ToHashSet();
        foreach (var f in far.FarComputers(now, new HashSet<string>(heard), new HashSet<string>(mine)))
        {
            if (Resolve(f.Token) is not { } who || SuperDropBluetoothCenter.ParseId(who) is not { } id || !trust.IsTrusted(id) || trust.IsBlocked(id)) { strangers++; continue; }
            if (onNetwork.Contains(id) || bluetooth.HeardTrusted.Contains(id)) continue;   // heard or on the network: drawn the ordinary way
            var relayId = Resolve(f.Relay) is { } r && SuperDropBluetoothCenter.ParseId(r) is { } rid && (trust.IsTrusted(rid) || onNetwork.Contains(rid)) ? rid : null;
            var relayName = relayId is { } known ? service.Peers.FirstOrDefault(p => p.Id == known)?.Name ?? trust.TrustedEntry(known)?.Name ?? "" : "";
            if (!next.TryGetValue(id, out var old) || f.Steps < old.Steps) { next[id] = (relayName.Length == 0 ? "another computer" : relayName, f.Steps); tokens[id] = (SuperDropRadioBytes.FromHex(f.Token)!, f.Steps); }
        }
        strangersFar = strangers;
        reachedTokens = tokens;
        static string Key(IReadOnlyDictionary<SuperDropId, (string Relay, int Steps)> d) => string.Join("|", d.OrderBy(p => p.Key.Text, StringComparer.Ordinal).Select(p => $"{p.Key.Text}:{p.Value.Relay}:{p.Value.Steps}"));
        if (Key(next) != Key(reached))
        {
            reached = next;
            service.Near.Via = next;
            service.NearChanged();
        }
    }

    // ---- saying (every 15 s, to the computers this one hears)

    private void Tick()
    {
        if (!bluetooth.Enabled) return;
        Reconcile();
        if (!Passing) return;
        var t = bluetooth.Now;
        if (t - lastSent < SuperDropWhoIsNear.SendSeconds) return;
        if (bluetooth.OwnTokenNow() is not { } me) return;
        var measured = bluetooth.MeasuredTokens();
        if (measured.Count == 0) return;
        lastSent = t;
        var message = SuperDropWhoIsNear.Compose(me, measured, far.Learned(DateTimeOffset.UtcNow));
        if (SuperDropWhoIsNear.Encode(message) is not { } bytes) return;
        var frame = SuperDropPassOnLink.EncodeWhoIsNear(bytes);
        foreach (var (token, _) in measured.Take(SuperDropPassOnLimits.ConcurrentPasses))
        {
            var key = SuperDropRadioBytes.Hex(token);
            if (!sending.Add(key)) continue;
            _ = SendAsync(token, key, frame);
        }
    }

    private async Task SendAsync(byte[] token, string key, byte[] frame)
    {
        try
        {
            var link = await bluetooth.OpenLinkToTokenAsync(token);
            linksOpened++;
            if (link is null) return;
            link.Send(frame);
            nearSent++;
            await Task.Delay(400);
            link.Close();
        }
        finally { sending.Remove(key); }
    }

    // ---- state (never a token, a key or a name that was not shown)

    public object TestState() => new
    {
        helpOn = Help, helpStored = HelpStored, exchangeAvailable = ExchangeAvailable, passing = Passing,
        carrier = new { nearHeard, nearSent, nearRefused, envelopesHeard, linksOpened, senders = far.SenderCount, learned = far.Learned(DateTimeOffset.UtcNow).Count },
        strangersFar, exchange = ExchangeState(),
        reached = reached.Select(p => new { id = p.Key.Text, via = p.Value.Relay, steps = p.Value.Steps }).OrderBy(x => x.id).ToList(),
    };
}
