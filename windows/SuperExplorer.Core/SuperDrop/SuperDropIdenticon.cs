namespace SuperExplorer.Core.SuperDrop;

/// <summary>The small picture that goes with an ID (§4): 5×5, mirrored, and one of eight named colours.</summary>
public sealed class SuperDropIdenticon
{
    public static readonly IReadOnlyList<string> HueNames = ["red", "orange", "yellow", "green", "teal", "blue", "purple", "pink"];

    /// <summary>[row][column], row 0 on top.</summary>
    public bool[][] Cells { get; }
    public int HueIndex { get; }
    public int? ChosenHueIndex { get; }
    public string HueName => HueNames[HueIndex];
    public int DrawnHueIndex => ChosenHueIndex ?? HueIndex;
    public string DrawnHueName => HueNames[DrawnHueIndex];

    /// <summary>The hue name of a chosen colour (ASCII case-insensitive, no spaces); null when it is none of the eight.</summary>
    public static string? HueNameOf(string chosen)
    {
        var lower = SuperDropHelloText.AsciiLower(chosen);
        return HueNames.Contains(lower) ? lower : null;
    }

    public SuperDropIdenticon(SuperDropId id, string? chosen = null)
    {
        var bytes = id.Bytes.ToArray();
        bool Bit(int index) => ((bytes[index / 8] >> (7 - index % 8)) & 1) == 1;
        var grid = new bool[5][];
        for (var row = 0; row < 5; row++)
        {
            var l0 = Bit(row * 3);
            var l1 = Bit(row * 3 + 1);
            var l2 = Bit(row * 3 + 2);
            grid[row] = [l0, l1, l2, l1, l0];
        }
        if (!grid.SelectMany(r => r).Any(c => c)) grid[2][2] = true;
        Cells = grid;
        HueIndex = bytes[2] % 8;
        ChosenHueIndex = chosen is null ? null : HueNameOf(chosen) is { } n ? HueNames.ToList().IndexOf(n) : null;
    }

    /// <summary>"#.#.#" per row.</summary>
    public IReadOnlyList<string> Rows => Cells.Select(r => new string(r.Select(c => c ? '#' : '.').ToArray())).ToList();
}
