using System.Runtime.InteropServices;

namespace SuperExplorer.Shell.ContextMenu;

// Win32 menus, hidden windows and the shell's menu interfaces, written out here (like ShellEngine's) because the helper calls
// them through managed wrappers, which the CsWin32 settings of this project do not generate.
internal static class MenuNative
{
    public const uint GcsVerbW = 4;
    public const uint CmfExplore = 0x4, CmfCanRename = 0x10, CmfItemMenu = 0x80, CmfExtendedVerbs = 0x100;
    public const uint MfByPosition = 0x400, MfByCommand = 0;
    public const uint TpmRightButton = 0x2, TpmReturnCmd = 0x100;
    public const uint MiimState = 0x1, MiimId = 0x2, MiimSubmenu = 0x4, MiimString = 0x40, MiimBitmap = 0x80, MiimFtype = 0x100;
    public const uint MftSeparator = 0x800, MfsGrayed = 0x3, MfsChecked = 0x8, MfsDefault = 0x1000;
    public const int WmApp = 0x8000;

    [StructLayout(LayoutKind.Sequential)]
    public struct MenuItemInfo
    {
        public uint Size, Mask, Type, State, Id;
        public nint SubMenu, Checked, Unchecked, Data, TypeData;
        public uint Length;
        public nint Bitmap;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct InvokeInfo
    {
        public int Size;
        public uint Mask;
        public nint Window;
        public nint Verb;
        [MarshalAs(UnmanagedType.LPStr)] public string? Parameters;
        [MarshalAs(UnmanagedType.LPStr)] public string? Directory;
        public int Show;
        public uint HotKey;
        public nint Icon;
        [MarshalAs(UnmanagedType.LPStr)] public string? Title;
        public nint VerbW;
        public string? ParametersW;
        public string? DirectoryW;
        public string? TitleW;
        public int X, Y;
    }

    public delegate nint WindowProc(nint window, uint message, nint wParam, nint lParam);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct WindowClass
    {
        public uint Style;
        public WindowProc Proc;
        public int ClassExtra, WindowExtra;
        public nint Instance, Icon, Cursor, Background;
        public string? MenuName;
        public string ClassName;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct Message
    {
        public nint Window;
        public uint Id;
        public nint WParam, LParam;
        public uint Time;
        public int X, Y;
    }

    [DllImport("user32.dll")] public static extern nint CreatePopupMenu();
    [DllImport("user32.dll")] public static extern bool DestroyMenu(nint menu);
    [DllImport("user32.dll")] public static extern int GetMenuItemCount(nint menu);
    [DllImport("user32.dll")] public static extern bool DeleteMenu(nint menu, uint position, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool InsertMenuItemW(nint menu, uint item, bool byPosition, ref MenuItemInfo info);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool GetMenuItemInfoW(nint menu, uint item, bool byPosition, ref MenuItemInfo info);
    [DllImport("user32.dll")] public static extern bool SetMenuDefaultItem(nint menu, uint item, uint byPosition);
    [DllImport("user32.dll")] public static extern int TrackPopupMenuEx(nint menu, uint flags, int x, int y, nint window, nint parameters);
    [DllImport("user32.dll")] public static extern bool EndMenu();

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern ushort RegisterClassW(ref WindowClass type);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern nint CreateWindowExW(uint extendedStyle, string className, string title, uint style, int x, int y, int width, int height, nint parent, nint menu, nint instance, nint parameter);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern nint DefWindowProcW(nint window, uint message, nint wParam, nint lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetMessageW(out Message message, nint window, uint min, uint max);
    [DllImport("user32.dll")] public static extern bool TranslateMessage(ref Message message);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern nint DispatchMessageW(ref Message message);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool PostMessageW(nint window, uint message, nint wParam, nint lParam);
    [DllImport("user32.dll")] public static extern void PostQuitMessage(int code);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(nint window);
    [DllImport("user32.dll")] public static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint from, uint to, bool attach);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(nint window, int command);
    [DllImport("user32.dll")] public static extern bool SetActiveWindow(nint window);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(nint window, out uint process);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(nint window);
    public delegate bool EnumProc(nint window, nint parameter);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc callback, nint parameter);
    [DllImport("user32.dll")] public static extern short GetKeyState(int key);
    [DllImport("user32.dll")] public static extern uint GetDpiForSystem();
    [DllImport("kernel32.dll")] public static extern uint SetErrorMode(uint mode);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern nint LoadLibraryW(string name);
    [DllImport("kernel32.dll")] public static extern nint GetProcAddress(nint module, nint ordinal);
    [DllImport("ole32.dll")] public static extern int OleInitialize(nint reserved);

    [DllImport("shell32.dll")] public static extern int SHBindToParent(nint item, in Guid iid, out nint folder, out nint child);
    [DllImport("shell32.dll")] public static extern int SHBindToObject(nint parent, nint item, nint bindContext, in Guid iid, out nint result);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern bool SHObjectProperties(nint window, uint type, string path, string? page);
    [DllImport("shell32.dll")] public static extern int SHMultiFileProperties(nint dataObject, uint flags);

    [ComImport, Guid("000214E6-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IShellFolder
    {
        [PreserveSig] int ParseDisplayName(nint window, nint bindContext, [MarshalAs(UnmanagedType.LPWStr)] string name, nint eaten, out nint item, nint attributes);
        [PreserveSig] int EnumObjects(nint window, uint flags, out nint list);
        [PreserveSig] int BindToObject(nint item, nint bindContext, in Guid iid, out nint result);
        [PreserveSig] int BindToStorage(nint item, nint bindContext, in Guid iid, out nint result);
        [PreserveSig] int CompareIDs(nint parameter, nint first, nint second);
        [PreserveSig] int CreateViewObject(nint window, in Guid iid, out nint result);
        [PreserveSig] int GetAttributesOf(uint count, [MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 0)] nint[] items, ref uint attributes);
        [PreserveSig] int GetUIObjectOf(nint window, uint count, [MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 1)] nint[] items, in Guid iid, nint reserved, out nint result);
    }

    [ComImport, Guid("000214e4-0000-0000-c000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IContextMenu
    {
        [PreserveSig] int QueryContextMenu(nint menu, uint index, uint first, uint last, uint flags);
        [PreserveSig] int InvokeCommand(ref InvokeInfo info);
        [PreserveSig] int GetCommandString(nint command, uint type, nint reserved, nint name, uint length);
    }

    [ComImport, Guid("000214f4-0000-0000-c000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IContextMenu2
    {
        [PreserveSig] int QueryContextMenu(nint menu, uint index, uint first, uint last, uint flags);
        [PreserveSig] int InvokeCommand(ref InvokeInfo info);
        [PreserveSig] int GetCommandString(nint command, uint type, nint reserved, nint name, uint length);
        [PreserveSig] int HandleMenuMsg(uint message, nint wParam, nint lParam);
    }

    [ComImport, Guid("BCFCE0A0-EC17-11d0-8D10-00A0C90F2719"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IContextMenu3
    {
        [PreserveSig] int QueryContextMenu(nint menu, uint index, uint first, uint last, uint flags);
        [PreserveSig] int InvokeCommand(ref InvokeInfo info);
        [PreserveSig] int GetCommandString(nint command, uint type, nint reserved, nint name, uint length);
        [PreserveSig] int HandleMenuMsg(uint message, nint wParam, nint lParam);
        [PreserveSig] int HandleMenuMsg2(uint message, nint wParam, nint lParam, out nint result);
    }

    /// <summary>A managed wrapper for a COM pointer we own, releasing the pointer itself.</summary>
    public static T? Wrap<T>(nint pointer) where T : class
    {
        if (pointer == 0) return null;
        try { return Marshal.GetObjectForIUnknown(pointer) as T; }
        finally { Marshal.Release(pointer); }
    }
}
