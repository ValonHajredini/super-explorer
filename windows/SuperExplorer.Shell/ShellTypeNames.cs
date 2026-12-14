using System.Collections.Concurrent;
using SuperExplorer.Core;
using Windows.Win32;
using Windows.Win32.Storage.FileSystem;
using Windows.Win32.UI.Shell;

namespace SuperExplorer.Shell;

/// <summary>
/// The Type column in the shell's own words ("File folder", "Text Document", "PNG File"), asked once per extension and kept: the
/// shell is asked by extension only (<c>SHGFI_USEFILEATTRIBUTES</c>), so no file is opened and a folder of 100,000 files costs one
/// question per kind of file.
/// </summary>
public static class ShellTypeNames
{
    private static readonly ConcurrentDictionary<string, string> ByExtension = new(StringComparer.OrdinalIgnoreCase);
    private static string? folderName;

    public static string For(string name, bool isDirectory)
    {
        if (isDirectory) return folderName ??= Ask("folder", FILE_FLAGS_AND_ATTRIBUTES.FILE_ATTRIBUTE_DIRECTORY) ?? Kinds.Fallback(name, true);
        var extension = Kinds.ExtensionOf(name);
        if (extension.Length == 0) return Kinds.Fallback(name, false);
        return ByExtension.GetOrAdd(extension, static (ext, fileName) =>
            Ask("x." + ext, FILE_FLAGS_AND_ATTRIBUTES.FILE_ATTRIBUTE_NORMAL) ?? Kinds.Fallback(fileName, false), name);
    }

    private static unsafe string? Ask(string name, FILE_FLAGS_AND_ATTRIBUTES attributes)
    {
        var info = new SHFILEINFOW();
        nuint ok;
        fixed (char* p = name)
            ok = PInvoke.SHGetFileInfo(p, attributes, &info, (uint)sizeof(SHFILEINFOW), SHGFI_FLAGS.SHGFI_TYPENAME | SHGFI_FLAGS.SHGFI_USEFILEATTRIBUTES);
        if (ok == 0) return null;
        var text = info.szTypeName.ToString();
        return text.Length == 0 ? null : text;
    }
}
