using System.Text;

namespace SuperExplorer.Core.SuperDrop;

/// <summary>Which system a transfer is received on. The Windows app applies <see cref="Windows"/>; <see cref="Mac"/> is the other column of §11 (what the Mac applies), kept so that every vector of the samples runs.</summary>
public enum SuperDropSystem { Mac, Windows }

/// <summary>
/// The name rules of one receiving system (rule book §11): what one component of a list becomes on that system and how two names that have become one are
/// told apart. Deterministic: two apps given the same input write the same name. Pure, no file system. Everything is done on Unicode scalars; no
/// normalisation is ever applied to a name that is written.
/// </summary>
public sealed class SuperDropNameRules(SuperDropSystem system)
{
    public static readonly SuperDropNameRules Mac = new(SuperDropSystem.Mac);
    public static readonly SuperDropNameRules Windows = new(SuperDropSystem.Windows);

    public const int MaxComponent = 255;
    public const int MaxExtension = 17;
    public const int PathReserve = 72;
    public const int FolderHeadroom = 64;
    public const int MinimumBudget = 100;
    public const int MinimumComponent = 8;

    public SuperDropSystem Platform { get; } = system;

    public static SuperDropNameRules For(SuperDropSystem system) => system == SuperDropSystem.Mac ? Mac : Windows;

    /// <summary>The longest whole path: the Mac's PATH_MAX of 1024 includes the NUL, Windows' MAX_PATH of 260 too.</summary>
    public static int MaxPath(SuperDropSystem system) => system == SuperDropSystem.Mac ? 1023 : 259;

    /// <summary>The units a name is measured in on this system: UTF-8 bytes on a Mac, UTF-16 code units on Windows.</summary>
    public int Length(string text)
    {
        var total = 0;
        foreach (var rune in text.EnumerateRunes()) total += Length(rune.Value);
        return total;
    }

    public int Length(int scalar) =>
        Platform == SuperDropSystem.Mac ? (scalar < 0x80 ? 1 : scalar < 0x800 ? 2 : scalar < 0x10000 ? 3 : 4) : (scalar > 0xFFFF ? 2 : 1);

    private int Length(List<int> scalars)
    {
        var total = 0;
        foreach (var s in scalars) total += Length(s);
        return total;
    }

    /// <summary>The room for the path of an entry: the longest path (components joined by '/') below a destination folder whose own path is <paramref name="destinationLength"/> units long (§11.4).</summary>
    public int PathBudget(int destinationLength) => Math.Max(MaxPath(Platform) - destinationLength - 1 - PathReserve, MinimumBudget);

    // MARK: one component

    /// <summary>What one component becomes (§11.2). <paramref name="topLevel"/>: the component names an item of the transfer itself. <c>Changed</c>: the result is not the input, scalar by scalar.</summary>
    public (string Name, bool Changed) Component(string raw, bool topLevel)
    {
        var input = Scalars(raw);
        var scalars = input.Where(s => !IsRemoved(s)).ToList();
        if (Platform == SuperDropSystem.Windows)
        {
            for (var i = 0; i < scalars.Count; i++) if (WindowsForbidden.Contains(scalars[i])) scalars[i] = '_';
            while (scalars.Count > 0 && scalars[^1] is '.' or ' ') scalars.RemoveAt(scalars.Count - 1);
        }
        else if (topLevel)
        {
            while (scalars.Count > 0 && scalars[0] == '.') scalars.RemoveAt(0);
        }
        if (scalars.Count == 0 || (scalars.Count == 1 && scalars[0] == '.') || (scalars.Count == 2 && scalars[0] == '.' && scalars[1] == '.')) scalars = Scalars("File");
        if (Platform == SuperDropSystem.Windows) scalars = AvoidingReserved(scalars);
        scalars = Fit(scalars, MaxComponent);
        if (Platform == SuperDropSystem.Windows) scalars = SettledForWindows(scalars, MaxComponent, "File");
        return (Text(scalars), !scalars.SequenceEqual(input));
    }

    private static bool IsRemoved(int s) => s < 0x20 || (s >= 0x7F && s <= 0x9F) || (s >= 0x202A && s <= 0x202E) || (s >= 0x2066 && s <= 0x2069);

    private static readonly HashSet<int> WindowsForbidden = ['<', '>', ':', '"', '/', '\\', '|', '?', '*'];

    /// <summary>The names Windows keeps for devices: the stem may not be one of them, in any case, with any extension. COM¹ COM² COM³ LPT¹ LPT² LPT³ count, as do COM0 and LPT0, CONIN$ and CONOUT$.</summary>
    private static readonly HashSet<string> ReservedStems = BuildReserved();

    private static HashSet<string> BuildReserved()
    {
        var names = new HashSet<string>(StringComparer.Ordinal) { "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$" };
        foreach (var d in "0123456789¹²³") { names.Add("COM" + d); names.Add("LPT" + d); }
        return names;
    }

    private static List<int> AvoidingReserved(List<int> scalars)
    {
        var stemEnd = scalars.IndexOf('.');
        if (stemEnd < 0) stemEnd = scalars.Count;
        var trimmedEnd = stemEnd;
        while (trimmedEnd > 0 && scalars[trimmedEnd - 1] == ' ') trimmedEnd--;
        // ASCII letters only are folded: that is how the file system compares device names
        var stem = Text(scalars.Take(trimmedEnd).Select(s => s is >= 'a' and <= 'z' ? s - 32 : s).ToList());
        if (!ReservedStems.Contains(stem)) return scalars;
        var result = scalars.Take(trimmedEnd).ToList();
        result.Add('_');
        result.AddRange(scalars.Skip(trimmedEnd));
        return result;
    }

    // MARK: extension and cutting

    /// <summary>The stem and the short extension of a name (.pdf, .tar), the extension empty when there is none.</summary>
    private (List<int> Stem, List<int> Ext) Split(List<int> scalars)
    {
        var dot = scalars.LastIndexOf('.');
        if (dot <= 0 || dot >= scalars.Count - 1) return (scalars, []);
        var ext = scalars.GetRange(dot, scalars.Count - dot);
        if (Length(ext) > MaxExtension || ext.Any(s => Rune.IsWhiteSpace(new Rune(s)))) return (scalars, []);
        return (scalars.GetRange(0, dot), ext);
    }

    /// <summary>The scalars cut to <paramref name="limit"/> units on a scalar boundary, the short extension kept (the stem gives way, never to nothing).</summary>
    private List<int> Fit(List<int> scalars, int limit)
    {
        if (Length(scalars) <= limit) return scalars;
        var (stem, ext) = Split(scalars);
        if (Length(ext) >= limit) { stem = scalars; ext = []; } // a one-unit limit keeps no extension
        var result = Prefix(stem, limit - Length(ext));
        result.AddRange(ext);
        return result;
    }

    private List<int> Prefix(List<int> scalars, int limit)
    {
        var used = 0;
        var result = new List<int>();
        foreach (var s in scalars)
        {
            var size = Length(s);
            if (used + size > limit) break;
            result.Add(s);
            used += size;
        }
        return result;
    }

    /// <summary>The name cut to <paramref name="limit"/> units (the short extension kept): a component that does not fit what is left of the path.</summary>
    public string Cut(string name, int limit)
    {
        var scalars = Fit(Scalars(name), Math.Max(limit, 1));
        if (Platform == SuperDropSystem.Windows) scalars = SettledForWindows(scalars, Math.Max(limit, 1), "_");
        if (scalars.Count == 0) scalars = ['_'];
        return Text(scalars);
    }

    /// <summary>Windows, after a cut: trailing dots and spaces go again, and a cut can leave a reserved stem the name did not have; step 7 is applied again and the name cut again, at most three rounds.</summary>
    private List<int> SettledForWindows(List<int> input, int limit, string empty)
    {
        var scalars = input;
        for (var round = 0; round < 3; round++)
        {
            while (scalars.Count > 0 && scalars[^1] is '.' or ' ') scalars = scalars.GetRange(0, scalars.Count - 1);
            if (scalars.Count == 0) return Scalars(empty);
            var fixedUp = AvoidingReserved(scalars);
            if (fixedUp.SequenceEqual(scalars)) return scalars;
            scalars = Fit(fixedUp, limit);
        }
        while (scalars.Count > 0 && scalars[^1] is '.' or ' ') scalars = scalars.GetRange(0, scalars.Count - 1);
        return scalars.Count == 0 ? Scalars(empty) : scalars;
    }

    // MARK: numbers

    /// <summary>The name tried the n-th time (n at least 2, §11.7): "stem 2.ext" for a file, "name 2" for a folder, a name without extension or one that only starts with a dot. The stem gives way when the name would be longer than <paramref name="limit"/>.</summary>
    public string Numbered(string name, int n, bool isFolder, int limit = MaxComponent)
    {
        if (n <= 1) return name;
        var scalars = Scalars(name);
        var (stem, ext) = isFolder ? (scalars, []) : Split(scalars);
        var suffix = Scalars(" " + n.ToString(System.Globalization.CultureInfo.InvariantCulture));
        var room = Math.Max(limit - Length(ext) - Length(suffix), 1);
        var result = Prefix(stem, room);
        result.AddRange(suffix);
        result.AddRange(ext);
        return Text(result);
    }

    // MARK: scalars

    internal static List<int> Scalars(string text)
    {
        var list = new List<int>(text.Length);
        foreach (var rune in text.EnumerateRunes()) list.Add(rune.Value);
        return list;
    }

    internal static string Text(List<int> scalars)
    {
        var sb = new StringBuilder(scalars.Count);
        foreach (var s in scalars) sb.Append(new Rune(s).ToString());
        return sb.ToString();
    }
}
