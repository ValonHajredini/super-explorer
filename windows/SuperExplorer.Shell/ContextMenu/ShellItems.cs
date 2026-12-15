using System.Runtime.InteropServices;
using SuperExplorer.Core;
using static SuperExplorer.Shell.ContextMenu.MenuNative;

namespace SuperExplorer.Shell.ContextMenu;

/// <summary>Paths as the shell's own menu and data object. Blocking; a single-threaded apartment thread.</summary>
internal static class ShellItems
{
    private static readonly Guid FolderId = typeof(IShellFolder).GUID;
    private static readonly Guid MenuId = typeof(IContextMenu).GUID;
    public static readonly Guid DataObjectId = new("0000010e-0000-0000-C000-000000000046");

    public static IContextMenu? MenuFor(IReadOnlyList<string> paths, nint window) =>
        Wrap<IContextMenu>(UIObject(paths, MenuId, window));

    /// <summary>The empty-space menu of a folder: Paste, New, Properties and what other programs add there.</summary>
    public static IContextMenu? BackgroundMenu(string folder, nint window)
    {
        var item = FileOpener.ItemIdListOf(folder);
        if (item == 0) return null;
        try
        {
            if (SHBindToObject(0, item, 0, FolderId, out var pointer) < 0 || Wrap<IShellFolder>(pointer) is not { } bound) return null;
            return bound.CreateViewObject(window, MenuId, out var menu) < 0 ? null : Wrap<IContextMenu>(menu);
        }
        finally { Marshal.FreeCoTaskMem(item); }
    }

    /// <summary>An interface of the items (which must share a folder), or 0. The caller releases it.</summary>
    public static nint UIObject(IReadOnlyList<string> paths, Guid iid, nint window)
    {
        if (paths.Count == 0 || !ContextMenuRules.ShellCanName(paths)) return 0;
        var parentPath = PathUtil.Parent(paths[0]);
        if (paths.Any(p => !PathUtil.Same(PathUtil.Parent(p), parentPath))) return 0;

        var first = FileOpener.ItemIdListOf(paths[0]);
        if (first == 0) return 0;
        var children = new List<nint>();
        var owned = new List<nint>();
        try
        {
            // child points into first
            if (SHBindToParent(first, FolderId, out var pointer, out var child) < 0 || Wrap<IShellFolder>(pointer) is not { } folder) return 0;
            children.Add(child);
            foreach (var path in paths.Skip(1))
            {
                if (folder.ParseDisplayName(window, 0, PathUtil.Name(path), 0, out var item, 0) < 0) return 0;
                owned.Add(item);
                children.Add(item);
            }
            return folder.GetUIObjectOf(window, (uint)children.Count, children.ToArray(), iid, 0, out var result) < 0 ? 0 : result;
        }
        finally
        {
            foreach (var item in owned) Marshal.FreeCoTaskMem(item);
            Marshal.FreeCoTaskMem(first);
        }
    }
}
