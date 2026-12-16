using System.Text;

namespace SuperExplorer.Core;

/// <summary>
/// Colour tags (w_40). Windows has no tags of its own, so these are the app's: a file's tags live in the NTFS alternate data stream
/// <see cref="TagCodec.StreamName"/> on the file itself (see <c>windows/README.md</c>, "Colour tags"). The colours and their
/// order are Finder's, so a Mac user finds what they know.
/// </summary>
public enum TagColor
{
    /// <summary>The value is the index written in the stream after the name.</summary>
    None = 0, Gray, Green, Purple, Blue, Yellow, Red, Orange,
}

public static class TagColors
{
    /// <summary>The colours in the order the Tags menu and the sidebar list them.</summary>
    public static readonly IReadOnlyList<TagColor> Order = [TagColor.Red, TagColor.Orange, TagColor.Yellow, TagColor.Green, TagColor.Blue, TagColor.Purple, TagColor.Gray];

    public static string Name(this TagColor color) => color switch
    {
        TagColor.Gray => "Gray",
        TagColor.Green => "Green",
        TagColor.Purple => "Purple",
        TagColor.Blue => "Blue",
        TagColor.Yellow => "Yellow",
        TagColor.Red => "Red",
        TagColor.Orange => "Orange",
        _ => "",
    };

    /// <summary>The colour as 0xRRGGBB. The accent-neutral system palette's reds, oranges…: a dot, not text, so fixed values (not themed).</summary>
    public static uint Rgb(this TagColor color) => color switch
    {
        TagColor.Gray => 0x8E8E93,
        TagColor.Green => 0x34C759,
        TagColor.Purple => 0xAF52DE,
        TagColor.Blue => 0x0A84FF,
        TagColor.Yellow => 0xFFCC00,
        TagColor.Red => 0xFF3B30,
        TagColor.Orange => 0xFF9500,
        _ => 0,
    };
}

/// <summary>One tag on a file: its name (what identifies it) and the colour drawn for it.</summary>
public readonly record struct FileTag(string Name, TagColor Color = TagColor.None);

public static class TagNames
{
    /// <summary>A tag name is at most this long (longer input is cut).</summary>
    public const int MaxLength = 100;

    /// <summary>What names are compared by: Unicode form and case ignored ("red" and "Red" are one tag).</summary>
    public static string Fold(string name) => name.Normalize(NormalizationForm.FormC).ToLowerInvariant();

    public static bool Same(string a, string b) => a == b || Fold(a) == Fold(b);

    /// <summary>
    /// What the user typed, made usable: control characters (a newline or tab would corrupt the stream) become spaces, the ends are
    /// trimmed, at most <see cref="MaxLength"/> characters. Null = nothing usable.
    /// </summary>
    public static string? Clean(string? input)
    {
        if (string.IsNullOrEmpty(input)) return null;
        var text = new StringBuilder(input.Length);
        foreach (var c in input) text.Append(char.IsControl(c) || c is '\u2028' or '\u2029' ? ' ' : c);
        var trimmed = text.ToString().Trim();
        if (trimmed.Length > MaxLength) trimmed = trimmed[..MaxLength].Trim();
        return trimmed.Length == 0 ? null : trimmed;
    }
}

/// <summary>The seven standard tags (their colours' names) and what a name means.</summary>
public static class StandardTags
{
    public static IReadOnlyList<FileTag> All { get; } = TagColors.Order.Select(c => new FileTag(c.Name(), c)).ToList();

    /// <summary>The colour of the standard tag called <paramref name="name"/> (case and form ignored); None for any other name.</summary>
    public static TagColor ColorOf(string name)
    {
        var folded = TagNames.Fold(name);
        foreach (var color in TagColors.Order)
            if (TagNames.Fold(color.Name()) == folded) return color;
        return TagColor.None;
    }
}

/// <summary>
/// The stream's text: one tag a line, <c>N&lt;TAB&gt;name</c> (N = the colour index 0…7), UTF-8. Names never hold a tab or a line break
/// (<see cref="TagNames.Clean"/>), so a line is always one tag. A line without a tab is a bare name (a tag no colour was given).
/// </summary>
public static class TagCodec
{
    /// <summary>The alternate data stream on the file.</summary>
    public const string StreamName = "SuperExplorer.Tags";

    private static readonly UTF8Encoding Strict = new(false, throwOnInvalidBytes: true);

    public static byte[] Encode(IEnumerable<FileTag> tags) =>
        Strict.GetBytes(string.Join('\n', tags.Select(t => (int)t.Color + "\t" + t.Name)));

    /// <summary>The tags a stream holds; null when it is not our text at all (invalid UTF-8): such a stream is never rewritten.</summary>
    public static IReadOnlyList<FileTag>? Decode(ReadOnlySpan<byte> bytes)
    {
        string text;
        try { text = Strict.GetString(bytes); }
        catch (DecoderFallbackException) { return null; }
        var tags = new List<FileTag>();
        foreach (var line in text.Split('\n'))
        {
            var row = line.TrimEnd('\r');
            if (row.Length == 0) continue;
            var tab = row.IndexOf('\t');
            if (tab == 1 && row[0] is >= '0' and <= '7')
            {
                if (TagNames.Clean(row[2..]) is { } named) tags.Add(new FileTag(named, (TagColor)(row[0] - '0')));
            }
            else if (TagNames.Clean(row) is { } bare) tags.Add(new FileTag(bare));
        }
        return tags;
    }
}

/// <summary>
/// What is known about the colour of tags that have a name of their own (<c>Urgent</c>): the colour travels with a file's entry, but a
/// file tagged without one (or by another build) says none. So the colour is remembered the first time a file shows it, and used for
/// the same name when a file says nothing.
/// </summary>
public sealed class TagColorBook
{
    public const int Capacity = 400;
    private readonly Dictionary<string, int> learned = [];

    public IReadOnlyDictionary<string, int> Learned => learned;

    /// <summary>Remembers the colour of every coloured tag in <paramref name="tags"/>; true if the book changed.</summary>
    public bool Learn(IEnumerable<FileTag> tags)
    {
        var changed = false;
        foreach (var tag in tags)
        {
            if (tag.Color == TagColor.None) continue;
            var key = TagNames.Fold(tag.Name);
            if (learned.TryGetValue(key, out var known) && known == (int)tag.Color) continue;
            if (!learned.ContainsKey(key) && learned.Count >= Capacity) continue;
            learned[key] = (int)tag.Color;
            changed = true;
        }
        return changed;
    }

    /// <summary>The colour to draw for the name: the standard colour of the name, else what was learned, else none.</summary>
    public TagColor ColorOf(string name) =>
        StandardTags.ColorOf(name) is var standard && standard != TagColor.None ? standard
        : learned.TryGetValue(TagNames.Fold(name), out var index) && index is >= 1 and <= 7 ? (TagColor)index : TagColor.None;

    /// <summary>The tag with its colour made known.</summary>
    public FileTag Resolve(FileTag tag) => tag.Color != TagColor.None ? tag : tag with { Color = ColorOf(tag.Name) };

    public static TagColorBook From(IReadOnlyDictionary<string, int>? stored)
    {
        var book = new TagColorBook();
        foreach (var (name, index) in stored ?? new Dictionary<string, int>())
            if (index is >= 1 and <= 7 && book.learned.Count < Capacity) book.learned[TagNames.Fold(name)] = index;
        return book;
    }
}

/// <summary>Which dots a file wears next to its name.</summary>
public static class TagDots
{
    public const int Max = 3;

    /// <summary>One dot per distinct colour, in the order the tags are on the file, at most <see cref="Max"/>; a tag without a colour draws none.</summary>
    public static IReadOnlyList<TagColor> Colors(IEnumerable<FileTag> tags)
    {
        var colors = new List<TagColor>();
        foreach (var tag in tags)
        {
            if (tag.Color == TagColor.None || colors.Contains(tag.Color)) continue;
            colors.Add(tag.Color);
            if (colors.Count == Max) break;
        }
        return colors;
    }

    /// <summary>The Tags column's text and a screen reader's: every name, with or without a colour.</summary>
    public static string Names(IEnumerable<FileTag> tags) => string.Join(", ", tags.Select(t => t.Name));
}
