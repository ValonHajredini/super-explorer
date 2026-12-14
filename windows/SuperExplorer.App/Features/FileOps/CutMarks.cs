using SuperExplorer.Core;

namespace SuperExplorer.App.Features.FileOps;

/// <summary>
/// The items that are cut: whatever the clipboard says is cut, whoever put it there. Views draw them faded and listen to
/// <see cref="Changed"/>.
/// </summary>
public static class CutMarks
{
    private static HashSet<string> cut = new(PathUtil.Comparer);

    public static event Action? Changed;

    public static IEnumerable<string> Paths => cut;
    public static bool Contains(string path) => cut.Count > 0 && cut.Contains(path);

    public static void Show(ClipboardFiles? files)
    {
        var next = new HashSet<string>(files is { Cut: true } ? files.Paths.Select(PathUtil.Normalize) : [], PathUtil.Comparer);
        if (next.SetEquals(cut)) return;
        cut = next;
        Changed?.Invoke();
    }
}
