using System.Runtime.CompilerServices;

namespace SuperExplorer.Core.Tests;

/// <summary>
/// w_59 (NB15, §20.3.1): the login helper never opens the signal key file. The app derives the tokens of the next three days and writes only those into
/// <c>signal-window.json</c>; the helper reads only that. This scans the helper's own source files for every name that could reach the keys.
/// </summary>
public class W59_HelperNeverNamesTheSignalKeysTests
{
    private static readonly string[] Forbidden = ["signal.json", "SuperDropSignalStore", "SuperDropSignalKeys", "SuperDropSignalFile", "ISuperDropSignalFile", "HeldKeys", "OwnKey", "OwnIfAny", "SetHeld", "RotateOwn"];

    private static string Windows([CallerFilePath] string here = "") => Path.GetFullPath(Path.Combine(Path.GetDirectoryName(here)!, ".."));

    /// <summary>The files that run in the helper process (the app's half of the lane, which does name the keys, is not among them).</summary>
    private static IEnumerable<string> HelperFiles()
    {
        var root = Windows();
        var appHelper = Path.Combine(root, "SuperExplorer.App", "Features", "SuperDrop", "Helper");
        foreach (var f in Directory.GetFiles(appHelper, "SuperDropHelper*.cs")) yield return f;
        yield return Path.Combine(appHelper, "SuperDropBluetoothSwitch.cs");
        yield return Path.Combine(root, "SuperExplorer.App", "E2E", "SuperDropHelperPipe.cs");
        foreach (var f in Directory.GetFiles(Path.Combine(root, "SuperExplorer.Shell", "SuperDrop", "Helper"), "*.cs")) yield return f;
    }

    [Fact]
    public void NoFileOfTheHelperNamesTheSignalKeyFileOrItsStore()
    {
        var files = HelperFiles().ToList();
        Assert.True(files.Count >= 8, "the scan found the helper's files");
        foreach (var file in files)
        {
            var text = File.ReadAllText(file);
            foreach (var word in Forbidden)
                Assert.False(text.Contains(word, StringComparison.Ordinal), $"{Path.GetFileName(file)} names \"{word}\": the helper must read only signal-window.json");
        }
    }

    [Fact]
    public void TheScanBitesTheAppsHalfDoesNameTheKeys()
    {
        var appHalf = Path.Combine(Windows(), "SuperExplorer.App", "Features", "SuperDrop", "Helper", "SuperDropReadyInBackground.cs");
        Assert.Contains("signal.json", File.ReadAllText(appHalf)); // the scan's words are the real ones
    }
}
