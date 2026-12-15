namespace SuperExplorer.Core;

/// <summary>The names of the shortcuts a drop makes ("a.txt - Shortcut.lnk"), as Explorer words them.</summary>
public static class ShortcutNames
{
    public static string For(string targetName, int n) =>
        n <= 1 ? $"{targetName} - Shortcut.lnk" : $"{targetName} - Shortcut ({n}).lnk";
}
