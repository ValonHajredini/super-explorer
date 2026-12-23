using Microsoft.UI.Xaml;
using SuperExplorer.App.Extensibility;
using SuperExplorer.Core;
using SuperExplorer.App.Model;
using SuperExplorer.Core.SuperDrop;

namespace SuperExplorer.App.Features.SuperDrop;

/// <summary>What a place under a node is handed: the window the map is in and the computer.</summary>
public sealed record SuperDropNodeContext(WindowContext Window, SuperDropPeerView Peer);

/// <summary>
/// Status text and buttons under a computer on the map (the send lane's "Sending…", "Cancel", "Send Files…"). Return null for nothing. Asked again
/// whenever <see cref="SuperDropSeams.Refresh"/> is called or the map changes; the element must not be kept.
/// </summary>
public sealed record SuperDropNodeContribution(string Id, int Order, Func<SuperDropNodeContext, FrameworkElement?> Create) : IContribution;

/// <summary>A card at the top of the map (a question that waits for an answer). Null = nothing now.</summary>
public sealed record SuperDropCardContribution(string Id, int Order, Func<WindowContext, FrameworkElement?> Create) : IContribution;

/// <summary>A line of a computer's right-click menu (Trust…, Send Files…). <c>When</c> null = always.</summary>
public sealed record SuperDropMenuContribution(string Id, int Order, string Title, Func<WindowContext, SuperDropPeerView, Task> Run) : IContribution
{
    public Func<SuperDropPeerView, bool>? When { get; init; }
}

/// <summary>Members another lane adds to the test state <c>features.superdrop</c> (the send lane's <c>incoming</c>, <c>outgoing</c>, <c>history</c>…).</summary>
public sealed record SuperDropStateContribution(string Id, int Order, Func<WindowContext, IReadOnlyDictionary<string, object?>> Provide) : IContribution;

/// <summary>A page of the map's switch besides Map and List (History): the send lane makes it, the map shows it.</summary>
public interface ISuperDropPage
{
    FrameworkElement Element { get; }
    /// <summary>Draw what the page shows now (asked when the page is chosen and when something changed).</summary>
    void Render();
}

/// <summary>One line under the map, with the buttons it offers. <see cref="Order"/>: the lowest shows; the others wait their turn.</summary>
public sealed record SuperDropNotice(string Id, int Order, string Text, string Glyph = "\uE946")
{
    public IReadOnlyList<SuperDropNoticeButton> Buttons { get; init; } = [];
    /// <summary>Null = the line cannot be sent away (it goes when what it says is over).</summary>
    public Action? Dismiss { get; init; }
}

public sealed record SuperDropNoticeButton(string Id, string Title, Action Run);

/// <summary>
/// The places the other lanes fill (§ hosting): contributions are added from a feature's <c>Register</c>; <see cref="Refresh"/> redraws every map.
/// The notices are one at a time, in <c>Order</c>.
/// </summary>
public static class SuperDropSeams
{
    public static ContributionList<SuperDropNodeContribution> NodeBelow { get; } = new();
    public static ContributionList<SuperDropCardContribution> TopCards { get; } = new();
    /// <summary>Small things at the bottom of the map (the links "Don't see a computer?" and "Connect by address…").</summary>
    public static ContributionList<SuperDropCardContribution> Footer { get; } = new();
    public static ContributionList<SuperDropMenuContribution> NodeMenu { get; } = new();
    public static ContributionList<SuperDropStateContribution> StateExtras { get; } = new();

    /// <summary>The History page (null = the map has no such page).</summary>
    public static Func<WindowContext, ISuperDropPage>? HistoryPage { get; set; }

    /// <summary>A click on a computer's node before the map takes it for a selection (the send lane's choose mode): true = handled.</summary>
    public static Func<WindowContext, SuperDropPeerView, bool>? NodeClicked { get; set; }
    /// <summary>Called once for every node's button as it is made (drops): the function gives the computer's current view.</summary>
    public static Action<WindowContext, FrameworkElement, Func<SuperDropPeerView?>>? DecorateNode { get; set; }

    /// <summary>"Send Files…" of a computer (the send lane sets it; null = the map offers no such button).</summary>
    public static Func<WindowContext, SuperDropPeerView, Task>? SendFiles { get; set; }

    private static readonly List<SuperDropNotice> Posted = [];

    /// <summary>A notice posted by another lane (replaces one with the same id).</summary>
    public static void Post(SuperDropNotice notice)
    {
        Posted.RemoveAll(n => n.Id == notice.Id);
        Posted.Add(notice);
        Refresh();
    }

    public static void Withdraw(string id)
    {
        if (Posted.RemoveAll(n => n.Id == id) > 0) Refresh();
    }

    public static IReadOnlyList<SuperDropNotice> PostedNotices => Posted.ToList();

    /// <summary>A map came on screen (true) or went away (false): the near lane listens by Bluetooth only while one is shown (§20.1).</summary>
    public static event Action<WindowContext, bool>? MapShown;
    public static void NoteMap(WindowContext window, bool shown) => MapShown?.Invoke(window, shown);

    /// <summary>The maps draw again (something under a node or on top of the map changed).</summary>
    public static event Action? Refreshed;
    /// <summary>Counts every Refresh: a view that draws from the seams skips a redraw while this and its own facts are unchanged.</summary>
    public static int Version { get; private set; }
    public static int RefreshCount { get; private set; }
    public static void Refresh() { Version++; RefreshCount++; Refreshed?.Invoke(); }
}
