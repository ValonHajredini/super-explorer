using System.Runtime.InteropServices;
using SuperExplorer.Core;

namespace SuperExplorer.Shell.ContextMenu;

/// <summary>
/// The applications Windows says open a type of file (<c>SHAssocEnumHandlers</c>), the default one marked. Blocking; a
/// single-threaded apartment thread.
/// </summary>
internal static class OpenWithHandlers
{
    private const int Recommended = 1;

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SHAssocEnumHandlers(string extra, int filter, out IEnumAssocHandlers? handlers);

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    private static extern int AssocQueryStringW(uint flags, int what, string association, string? extra, [Out] char[]? text, ref uint length);

    private const uint NoTruncate = 0x20;
    private const int Executable = 2, FriendlyAppName = 4;

    [ComImport, Guid("973810ae-9599-4b88-9e4d-6ee98c9552da"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IEnumAssocHandlers
    {
        [PreserveSig] int Next(uint count, out IAssocHandler? handler, out uint fetched);
    }

    [ComImport, Guid("F04061AC-1659-4a3f-A954-775AA57FC083"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IAssocHandler
    {
        [PreserveSig] int GetName([MarshalAs(UnmanagedType.LPWStr)] out string name);
        [PreserveSig] int GetUIName([MarshalAs(UnmanagedType.LPWStr)] out string name);
        [PreserveSig] int GetIconLocation([MarshalAs(UnmanagedType.LPWStr)] out string path, out int index);
        [PreserveSig] int IsRecommended();
        [PreserveSig] int MakeDefault([MarshalAs(UnmanagedType.LPWStr)] string description);
        [PreserveSig] int Invoke(nint dataObject);
    }

    internal sealed record Found(OpenWithApp App, IAssocHandler Handler);

    private static string? Query(int what, string extension)
    {
        uint length = 1024;
        var text = new char[length];
        if (AssocQueryStringW(NoTruncate, what, extension, null, text, ref length) != 0 || length < 2) return null;
        return new string(text, 0, (int)length - 1);
    }

    /// <summary>The handlers of an extension (".txt"; "" = none), tidied: the default first.</summary>
    public static IReadOnlyList<Found> For(string extension)
    {
        if (extension.Length < 2) return [];
        var program = Query(Executable, extension);
        var friendly = Query(FriendlyAppName, extension);
        var found = new List<Found>();
        // the recommended ones; a type nobody claims has none, and then "Choose another app" is what there is
        if (SHAssocEnumHandlers(extension, Recommended, out var handlers) != 0 || handlers == null) return [];
        while (found.Count < 100 && handlers.Next(1, out var handler, out var fetched) == 0 && fetched == 1 && handler != null)
        {
            if (handler.GetName(out var id) != 0 || handler.GetUIName(out var name) != 0) continue;
            var isDefault = (program != null && id.Equals(program, StringComparison.OrdinalIgnoreCase))
                || (friendly != null && name.Equals(friendly, StringComparison.CurrentCultureIgnoreCase));
            found.Add(new Found(new OpenWithApp(id, name, isDefault, handler.IsRecommended() == 0), handler));
        }
        // the default may not call itself recommended: take it from the whole list
        if (found.All(f => !f.App.IsDefault) && (program != null || friendly != null)
            && SHAssocEnumHandlers(extension, 0, out var all) == 0 && all != null)
        {
            for (var i = 0; i < 300 && all.Next(1, out var handler, out var fetched) == 0 && fetched == 1 && handler != null; i++)
            {
                if (handler.GetName(out var id) != 0 || handler.GetUIName(out var name) != 0) continue;
                if ((program == null || !id.Equals(program, StringComparison.OrdinalIgnoreCase))
                    && (friendly == null || !name.Equals(friendly, StringComparison.CurrentCultureIgnoreCase))) continue;
                found.Add(new Found(new OpenWithApp(id, name, true, false), handler));
                break;
            }
        }
        var tidy = OpenWithApps.Tidy(found.Select(f => f.App), LogicalNameComparer.Instance);
        return tidy.Select(app => found.First(f => f.App.Id == app.Id && f.App.IsDefault == app.IsDefault)).ToList();
    }

    /// <summary>The apps that open every one of the files, with the handler (of the first file's kind) that runs each.</summary>
    public static IReadOnlyList<Found> ForFiles(IReadOnlyList<string> paths)
    {
        var extensions = paths.Select(p => Path.GetExtension(p).ToLowerInvariant()).Distinct().ToList();
        if (extensions.Count == 0 || extensions.Count > OpenWithApps.MaxTypes) return [];
        var lists = extensions.Select(For).ToList();
        if (lists.Count == 1) return lists[0];
        var common = OpenWithApps.Combine(lists.Select(l => (IReadOnlyList<OpenWithApp>)l.Select(f => f.App).ToList()).ToList(),
            LogicalNameComparer.Instance);
        return common.Select(app => lists[0].First(f => f.App.Name.Equals(app.Name, StringComparison.CurrentCultureIgnoreCase))
            with { App = app }).ToList();
    }
}
