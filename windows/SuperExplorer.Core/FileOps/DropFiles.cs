using System.Text;

namespace SuperExplorer.Core;

/// <summary>The clipboard's file formats as Explorer reads and writes them: <c>CF_HDROP</c> and "Preferred DropEffect".</summary>
public static class DropFiles
{
    public const uint EffectCopy = 1, EffectMove = 2, EffectLink = 4;

    /// <summary>A <c>DROPFILES</c> block: a 20-byte header, then the paths in UTF-16, each ended by a zero, and one more zero.</summary>
    public static byte[] Build(IReadOnlyList<string> paths)
    {
        var list = Encoding.Unicode.GetBytes(string.Concat(paths.Select(p => p + "\0")) + "\0");
        var block = new byte[20 + list.Length];
        BitConverter.GetBytes(20).CopyTo(block, 0); // pFiles: where the list starts
        BitConverter.GetBytes(1).CopyTo(block, 16); // fWide
        list.CopyTo(block, 20);
        return block;
    }

    /// <summary>Explorer writes copy as "copy or link" and cut as "move".</summary>
    public static uint Effect(bool cut) => cut ? EffectMove : EffectCopy | EffectLink;

    /// <summary>Only a move with no copy offered is a cut; anything unsure is a copy (the originals stay).</summary>
    public static bool IsCut(uint effect) => (effect & EffectMove) != 0 && (effect & EffectCopy) == 0;
}
