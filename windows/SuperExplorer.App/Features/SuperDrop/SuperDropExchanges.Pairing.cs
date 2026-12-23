using System.Net;
using SuperExplorer.App.Features.Transfers;
using SuperExplorer.App.Model;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

public sealed partial class SuperDropExchanges
{
    private readonly HashSet<string> pairingsWatched = [];
    private readonly Dictionary<string, string> pairingNotes = [];

    /// <summary>What the node of a computer says about the last pairing with it (a sentence that stays until the next pairing).</summary>
    public string? PairingNote(SuperDropId id) => pairingNotes.GetValueOrDefault(id.Text);

    public SuperDropPairingInfo? PairingWith(SuperDropId id) =>
        engine?.Pairings.Where(p => p.Peer.Id == id && p.Result is null).LastOrDefault();

    private void OnPairing(SuperDropPairingInfo info)
    {
        if (pairingsWatched.Add(info.Id)) info.Changed += _ => queue.TryEnqueue(() => PairingChanged(info));
        PairingChanged(info);
    }

    private void PairingChanged(SuperDropPairingInfo info)
    {
        var key = "pair:" + info.Id;
        var peer = Plain(info.Peer.Name);
        if (info.Alone && info.Incoming && info.Result is null)
            center.SetQuestion(key, () => new SuperDropPairingCard(this, info, SuperDropCardStyle.Popover));
        else if (info.Alone) center.RemoveQuestion(key);
        if (info.Result is { } result)
        {
            pairingNotes[info.Peer.Id.Text] = PairingWords.Result(result, peer);
            if (result.Kind == SuperDropPairingResultKind.Trusted)
                service?.ChangeTrust(book => { if (!book.IsTrusted(info.Peer.Id)) book.Trust(info.Peer.Id, info.Peer.Name, DateTimeOffset.UtcNow); });
            else service?.ChangeTrust(_ => { });
        }
        else pairingNotes.Remove(info.Peer.Id.Text);
        PairingLog.Add(new { id = info.Id, peer = info.Peer.Id.Text, alone = info.Alone, incoming = info.Incoming, code = info.Code, myPress = info.MyPress, peerPress = info.PeerPress, outcome = info.Result?.Kind.ToString().ToLowerInvariant() });
        SuperDropSeams.Refresh();
        Changed?.Invoke();
    }

    public List<object> PairingLog { get; } = [];

    /// <summary>"Trust…" with no file (§14.6).</summary>
    public async void StartTrust(SuperDropId id)
    {
        if (engine is null) return;
        try
        {
            var (info, sentence) = await engine.StartTrustAsync(id);
            if (info is not null) { OnPairing(info); return; }
            // Nothing answered, or it said no: the reason stands under the computer.
            if (sentence is null) return;
            pairingNotes[id.Text] = sentence;
        }
        catch (Exception)
        {
            // the engine was closed under the call: nothing to show, and never a crash
            return;
        }
        SuperDropSeams.Refresh();
        Changed?.Invoke();
    }

    public void Forget(SuperDropId id) => engine?.Forget(id);

    /// <summary>How the sends began (menu, file-menu, drop, dropstack, choose): for the test state only.</summary>
    public List<string> Ways { get; } = [];

    /// <summary>A click that cannot send says why, in words (§18.1); a drop is refused by its cursor instead.</summary>
    public async Task ExplainRefusalAsync(WindowContext window, SuperDropPeerView peer, bool nothingToSend = false)
    {
        var name = Plain(peer.Name);
        var (title, detail) = nothingToSend ? (SuperDropSendText.NothingToSend, "")
            : peer.Blocked ? (SuperDropSendText.IsBlocked(name), SuperDropSendText.IsBlockedDetail)
            : (SuperDropSendText.CantReach(name), peer.WhyNot ?? SuperDropSendText.CantReachDetail);
        LastRefusal = title;
        Told.Add(title);
        await window.TellAsync(title, detail);
    }

    // ---- connect by address (§19.4)

    /// <summary>Computers every connection to failed (the checklist's guest-network sentence).</summary>
    public List<string> Unreachable { get; } = [];

    public List<object> ConnectLog { get; } = [];

    /// <summary>Connects to a typed address. Null = the computer is on the map now; else the sentence to show.</summary>
    public async Task<string?> ConnectAsync(string typed)
    {
        if (engine is null || service is null) return SuperDropConnectText.NothingAnswered(typed.Trim());
        SuperDropConnectResult result;
        try { result = await engine.ConnectAsync(typed); }
        catch (Exception) { return SuperDropConnectText.NothingAnswered(typed.Trim()); }
        string? sentence = result.Sentence;
        if (result.Found is { } found && result.Endpoint is { } endpoint)
        {
            if (service.Peers.Any(p => p.Id == found.Id && !service.IsAddedByAddress(p.Id)) && result.Incompatible is null) sentence = SuperDropConnectText.NotNeeded(Plain(found.Name));
            else
            {
                var hello = result.Hello;
                service.AddByAddress(found.Id, found.Name, found.Os, endpoint, hello?.Versions.DefaultIfEmpty(1).Max() ?? 1, hello?.OldestVersion ?? 1, hello?.AppVersion);
                RememberTyped(found, endpoint, hello?.AppVersion);
                sentence = null;
            }
        }
        Log.Write("connect", result.Found?.Id.Short, sentence is null ? "found" : result.Incompatible is not null ? "incompatible" : "not reached");
        Log.Engine(engine.LogLines);
        ConnectLog.Add(new { address = typed.Trim(), found = result.Found?.Id.Text, name = result.Found?.Name, sentence, incompatible = result.Incompatible is not null });
        SuperDropSeams.Refresh();
        Changed?.Invoke();
        return sentence;
    }

    // ---- typed computers come back by themselves (§19.4)

    private SuperDropTypedStore TypedStore => new(new SuperDropSettingsFiles(services.Environment.UserData));
    public int TypedRetries { get; private set; }
    public int TypedRetriesSkipped { get; private set; }
    public List<string> TypedRetryLog { get; } = [];

    private IReadOnlyList<string> CurrentNetworks() =>
        service?.Links.Select(l => l.Link.Fingerprint).Where(f => !string.IsNullOrEmpty(f)).Select(f => f!).Distinct().ToList() ?? [];

    /// <summary>A computer found by a typed address is remembered by its ID, with the networks it answered on (an entry with none is never tried again by itself).</summary>
    private void RememberTyped(SuperDropPeerRef found, IPEndPoint endpoint, string? appVersion)
    {
        try
        {
            TypedStore.Update(book => book.Remember(new SuperDropTypedEntry
            {
                Id = found.Id, Name = found.Name, OS = found.Os, Address = endpoint.ToString(), LastSeen = DateTimeOffset.UtcNow,
                AppVersion = appVersion, Networks = SuperDropTypedEntry.CleanNetworks(CurrentNetworks()),
            }));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private void RetryTypedLater()
    {
        // never for a person who never used Super Drop: the engine only exists once the service started, and the book is empty until a typed address worked
        _ = Task.Run(async () =>
        {
            await Task.Delay(IsE2E ? 500 : 3000).ConfigureAwait(false); // the networks are read again first
            queue.TryEnqueue(() => _ = RetryTypedAsync());
        });
    }

    /// <summary>Tries each remembered typed computer that §19.4 allows (never when this PC is Nobody; only trusted ones when "trusted only"; only on a network it answered on).</summary>
    private async Task RetryTypedAsync()
    {
        if (engine is null || service is null) return;
        var networks = CurrentNetworks();
        var trusted = service.Trust.Book();
        foreach (var entry in TypedStore.Book().Entries.ToList())
        {
            if (!SuperDropTypedRetry.MayRetry(entry, service.Visibility, trusted.IsTrusted(entry.Id), networks)) { TypedRetriesSkipped++; continue; }
            if (service.Peers.Any(p => p.Id == entry.Id && !service.IsAddedByAddress(p.Id))) continue; // it is on the map already
            TypedRetries++;
            Log.Write("typed-retry", entry.Id.Short);
            SuperDropConnectResult result;
            try { result = await engine.ConnectAsync(entry.Address); }
            catch (Exception) { continue; }
            // the line shows our certificate to whatever answers there: only the computer remembered is taken (a different ID adds nothing)
            if (result.Found is { } found && found.Id == entry.Id && result.Endpoint is { } endpoint && result.Incompatible is null)
            {
                service.AddByAddress(found.Id, found.Name, found.Os, endpoint, result.Hello?.Versions.DefaultIfEmpty(1).Max() ?? 1, result.Hello?.OldestVersion ?? 1, result.Hello?.AppVersion);
                TypedRetryLog.Add(found.Id.Short);
            }
        }
        SuperDropSeams.Refresh();
        Changed?.Invoke();
    }
}
