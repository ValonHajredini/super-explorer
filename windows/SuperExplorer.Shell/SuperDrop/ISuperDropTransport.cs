using System.Net;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.Shell.SuperDrop;

/// <summary>One way to reach a found computer: where to connect, and over what kind of road (rule book §15.1).</summary>
/// <param name="InterfaceId">Names the interface the road runs on (stable while it is up); null when unknown.</param>
public sealed record SuperDropEndpoint(IPAddress Address, int Port, SuperDropRoadKind Road, string? InterfaceId = null);

/// <summary>A Super Drop service that was found. <see cref="ServiceName"/> is only the handle for "gone" (§1.3); the ID is in the TXT record.</summary>
public sealed record SuperDropFoundService(string ServiceName, byte[] Txt, IReadOnlyList<SuperDropEndpoint> Endpoints);

/// <summary>Whether announcing and looking work, with a sentence when they do not.</summary>
public sealed record SuperDropTransportStatus(bool Announcing, bool Browsing, string? Problem = null);

/// <summary>
/// Finds the other computers and lets them find this one. Implementations: the system's DNS-SD, a shared folder (tests), silent (e2e without a folder).
/// Events may come on any thread; a service that changes is told again through <see cref="Found"/>.
/// </summary>
public interface ISuperDropTransport : IAsyncDisposable
{
    event Action<SuperDropFoundService>? Found;
    event Action<string>? Gone;
    event Action<SuperDropTransportStatus>? StatusChanged;
    SuperDropTransportStatus Status { get; }
    void StartBrowsing();
    /// <summary>Announces (or replaces the announcement); returns when it is handed to the system.</summary>
    Task AnnounceAsync(SuperDropId id, byte[] txt, int port, CancellationToken cancel = default);
    /// <summary>Withdraws the announcement (visibility Nobody, or leaving).</summary>
    Task WithdrawAsync(CancellationToken cancel = default);
}

/// <summary>A transport that can be told "the network changed or the PC woke": it looks again at once instead of at its next turn.</summary>
public interface ISuperDropRefreshable
{
    void RefreshDiscovery();
}
