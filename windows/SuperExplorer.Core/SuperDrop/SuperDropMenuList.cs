using System.Globalization;
using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>
/// The list of computers every "send from here" place offers (§18.1). One pure function, so a right-click menu, the File menu, the Drop Stack's button,
/// the sidebar and the map's drop all agree: trusted first (with the check), the others by name, grey computers shown and disabled, blocked ones
/// never listed, at most <see cref="MenuCap"/>, the rest behind "Other Computers…".
/// </summary>
public static class SuperDropMenuList
{
    public const int MenuCap = 12, SidebarCap = 8;

    /// <summary>What the list knows of one computer (the map's model, plus what the trust book says). LastSeen null = announces now; a date = a grey computer.</summary>
    public sealed record Candidate(SuperDropId Id, string Name, bool IsTrusted = false, bool IsBlocked = false, DateTimeOffset? LastSeen = null);

    public sealed record Entry(SuperDropId Id, string Name, bool IsTrusted, bool IsEnabled, DateTimeOffset? LastSeen);

    public sealed record Result(IReadOnlyList<Entry> Entries, int Hidden)
    {
        public bool IsEmpty => Entries.Count == 0;
        /// <summary>The menu has "Other Computers…" whenever there is at least one computer (it opens the map in choose mode).</summary>
        public bool OffersOthers => Entries.Count > 0;
        public IReadOnlyList<Entry> Choosable => Entries.Where(e => e.IsEnabled).ToList();
    }

    /// <summary>§18.1: announcing + trusted (by name), announcing + not trusted (by name), then grey ones; blocked never. Names compare without case and accents, then by ID.</summary>
    public static Result Build(IEnumerable<Candidate> candidates, int limit = MenuCap)
    {
        static int Rank(Candidate c) => c.LastSeen is not null ? 2 : c.IsTrusted ? 0 : 1;
        var sorted = candidates.Where(c => !c.IsBlocked)
            .OrderBy(Rank).ThenBy(c => Key(c.Name), StringComparer.Ordinal).ThenBy(c => c.Id.Text, StringComparer.Ordinal).ToList();
        var shown = sorted.Take(Math.Max(0, limit)).Select(c => new Entry(c.Id, c.Name, c.IsTrusted, c.LastSeen is null, c.LastSeen)).ToList();
        return new(shown, Math.Max(0, sorted.Count - shown.Count));
    }

    /// <summary>Case- and accent-insensitive key for ordering.</summary>
    public static string Key(string name)
    {
        var sb = new StringBuilder();
        foreach (var c in name.Normalize(NormalizationForm.FormD))
            if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark) sb.Append(c);
        return SuperDropNameKey.Of(sb.ToString());
    }
}

/// <summary>What may be sent from a selection or a drop (§18.1): files, folders and packages that exist and can be read. The host answers "is this sendable".</summary>
public static class SuperDropSendable
{
    /// <summary>Each path once (Windows compares paths without case), only what <paramref name="isSendable"/> accepts, in order.</summary>
    public static IReadOnlyList<string> Items(IEnumerable<string> paths, Func<string, bool> isSendable)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var result = new List<string>();
        foreach (var path in paths)
            if (seen.Add(path) && isSendable(path)) result.Add(path);
        return result;
    }
}

/// <summary>The words of the choose-mode strip (§18.3) and of the menus (§18.1), in one place. Windows says Explorer where the Mac says Finder.</summary>
public static class SuperDropSendText
{
    public const string SubmenuTitle = "Send with Super Drop";
    public const string ChooseCommandTitle = "Send with Super Drop…";
    public const string OtherComputers = "Other Computers…";
    public const string OpenSuperDrop = "Open Super Drop";
    public const string NobodyNearby = "No computers nearby";
    public const string More = "More…";
    public const string GreyTooltipPrefix = "Last seen";

    /// <summary>"“Report.pdf”" for one thing, else "3 items".</summary>
    public static string What(IReadOnlyList<string> names) => names.Count == 1 ? $"“{names[0]}”" : Formatting.ItemCount(names.Count, CultureInfo.InvariantCulture);

    /// <summary>"Choose a computer to send “Report.pdf”" / "Choose a computer to send 3 items".</summary>
    public static string ChooseStrip(IReadOnlyList<string> names) => "Choose a computer to send " + What(names);

    /// <summary>Why a click that cannot send says so, never silently (§18.3).</summary>
    public static string CantReach(string name) => $"“{name}” can’t be reached right now";
    public const string CantReachDetail = "Super Drop sends only to a computer that is on the map and announcing itself. Try again when it is back.";
    public static string IsBlocked(string name) => $"“{name}” is blocked";
    public const string IsBlockedDetail = "Unblock it in the settings to send to it.";
    public const string NothingToSend = "There is nothing to send";
}
