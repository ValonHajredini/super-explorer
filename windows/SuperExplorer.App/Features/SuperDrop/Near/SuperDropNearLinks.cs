using Microsoft.UI.Dispatching;
using SuperExplorer.Core.SuperDrop;
using SuperExplorer.Shell.SuperDrop.Radio;

namespace SuperExplorer.App.Features.SuperDrop;

public enum SuperDropLinkKind { Share, PassOn }

/// <summary>
/// The one place incoming Bluetooth links arrive (§23.5): the first frame says what the link is for. A Wi-Fi share is NB14's channel (it gets every byte read so far),
/// a passing-on frame (an envelope or a who-is-near) is ONE frame and the link ends. Anything else, or ten seconds of silence, closes it. One link that has not shown
/// its first frame is held at a time; a holder silent for half the cut-off is evicted by the next arrival.
/// </summary>
public static class SuperDropNearLinks
{
    private sealed class Hub
    {
        public Func<ISuperDropRadioLink, bool>? Share;
        public Action<byte[], bool>? PassOn;
        public ISuperDropRadioLink? Holder;
        public DateTime HolderSince;
        public int Evicted, Closed;
    }

    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<SuperDropBluetoothCenter, Hub> Hubs = [];

    /// <summary>Registers the share (<paramref name="share"/>: takes the link) once per Bluetooth centre.</summary>
    public static void Add(SuperDropBluetoothCenter bluetooth, SuperDropLinkKind kind, Func<ISuperDropRadioLink, bool> share)
    {
        var hub = HubFor(bluetooth);
        hub.Share = share;
    }

    /// <summary>Registers what a passing-on frame is given to (the envelope or the who-is-near bytes, and which one it is).</summary>
    public static void AddPassOn(SuperDropBluetoothCenter bluetooth, Action<byte[], bool> take) => HubFor(bluetooth).PassOn = take;

    public static (int Evicted, int Closed) Counts(SuperDropBluetoothCenter bluetooth) => Hubs.TryGetValue(bluetooth, out var h) ? (h.Evicted, h.Closed) : (0, 0);

    private static Hub HubFor(SuperDropBluetoothCenter bluetooth)
    {
        if (Hubs.TryGetValue(bluetooth, out var existing)) return existing;
        var hub = new Hub();
        Hubs.Add(bluetooth, hub);
        var queue = DispatcherQueue.GetForCurrentThread();
        bluetooth.IncomingLink = link => Incoming(hub, queue, link);
        return hub;
    }

    private static void Incoming(Hub hub, DispatcherQueue queue, ISuperDropRadioLink link)
    {
        double? silent = hub.Holder is null ? null : (DateTime.UtcNow - hub.HolderSince).TotalSeconds;
        switch (SuperDropPassOnLink.Admission.Decide(silent))
        {
            case SuperDropPassOnLink.AdmissionKind.Refuse: hub.Closed++; link.Close(); return;
            case SuperDropPassOnLink.AdmissionKind.EvictSilentAndTake: hub.Evicted++; hub.Holder?.Close(); break;
        }
        hub.Holder = link;
        hub.HolderSince = DateTime.UtcNow;
        var dispatcher = new SuperDropPassOnLink.Dispatcher();
        var decided = false;
        link.OnClosed = () => queue.TryEnqueue(() => { if (hub.Holder == link) hub.Holder = null; });
        link.OnData = bytes => queue.TryEnqueue(() =>
        {
            if (decided) return;
            switch (dispatcher.Append(bytes))
            {
                case SuperDropPassOnLink.Verdict.NeedMore or SuperDropPassOnLink.Verdict.Reading: return;
                case SuperDropPassOnLink.Verdict.ShareChannel share:
                    decided = true;
                    if (hub.Holder == link) hub.Holder = null;
                    if (hub.Share?.Invoke(link) == true) link.OnData?.Invoke(share.Replay); else link.Close();
                    return;
                case SuperDropPassOnLink.Verdict.Envelope env:
                    decided = true;
                    if (hub.Holder == link) hub.Holder = null;
                    hub.PassOn?.Invoke(env.Bytes, false);
                    link.Close();
                    return;
                case SuperDropPassOnLink.Verdict.WhoIsNear near:
                    decided = true;
                    if (hub.Holder == link) hub.Holder = null;
                    hub.PassOn?.Invoke(near.Bytes, true);
                    link.Close();
                    return;
                default:
                    decided = true;
                    if (hub.Holder == link) hub.Holder = null;
                    hub.Closed++;
                    link.Close();
                    return;
            }
        });
        _ = Task.Run(async () =>
        {
            await Task.Delay(TimeSpan.FromSeconds(SuperDropPassOnLink.IdleSeconds)).ConfigureAwait(false);
            queue.TryEnqueue(() => { if (!decided) { decided = true; if (hub.Holder == link) hub.Holder = null; hub.Closed++; link.Close(); } });
        });
    }
}
