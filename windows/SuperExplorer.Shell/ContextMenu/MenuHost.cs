using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using SuperExplorer.Core;
using static SuperExplorer.Shell.ContextMenu.MenuNative;

namespace SuperExplorer.Shell.ContextMenu;

/// <summary>
/// The menu helper: a process of the app's own that hosts the Windows right-click menu. Other programs' shell extensions are
/// loaded here and nowhere else, so one that crashes or hangs takes this process with it, not the app. It talks to the app over
/// its standard input and output, one JSON object per line, and ends when the app closes its end.
/// </summary>
public static class MenuHost
{
    public const string Argument = "--menu-host";
    /// <summary>Tests: allows <see cref="MenuRequest.Fault"/>, and ends at once when the app does.</summary>
    public const string SeamsArgument = "--seams";
    /// <summary><c>--parent &lt;pid&gt;</c>: the app that started this helper; the helper ends with it (see Session.Read).</summary>
    public const string ParentArgument = "--parent";

    public static int Run(string[] args)
    {
        // no "program has stopped working" box: the app notices and says what it can
        SetErrorMode(0x0001 | 0x0002 | 0x8000);
        // the apartment the shell wants (the thread is already STA)
        _ = OleInitialize(0);
        using var session = new Session(args.Contains(SeamsArgument), ParentOf(args));
        return session.Run();
    }

    private static int ParentOf(string[] args)
    {
        var at = Array.IndexOf(args, ParentArgument);
        return at >= 0 && at + 1 < args.Length && int.TryParse(args[at + 1], out var id) ? id : 0;
    }

    private sealed class Session : IDisposable
    {
        private const string ClassName = "SuperExplorer.MenuHost";
        private const uint FirstShell = 1, LastShell = 0x7FFF, FirstLine = 0x8000, FirstApp = 0x9000, OtherApp = 0x9FFF;
        private const uint InitMenuPopup = 0x117, DrawItem = 0x2B, MeasureItem = 0x2C, MenuChar = 0x120;

        private readonly bool seams;
        private readonly int parent;
        private readonly ConcurrentQueue<HostRequest> requests = new();
        private readonly TextWriter output;
        private readonly object writing = new();
        private readonly WindowProc proc;
        private readonly nint window;
        private Built? built;
        private bool tracking;

        /// <summary>A menu as built, kept while it can still be chosen from.</summary>
        private sealed class Built : IDisposable
        {
            public required HostRequest Request;
            public nint Menu;
            public IContextMenu? Shell;
            public readonly Dictionary<uint, string> Lines = [];
            public IReadOnlyList<OpenWithHandlers.Found> Apps = [];

            public void Dispose()
            {
                if (Menu != 0) DestroyMenu(Menu);
                Menu = 0;
                if (Shell != null) Marshal.FinalReleaseComObject(Shell);
                Shell = null;
            }
        }

        public Session(bool seams, int parent)
        {
            this.seams = seams;
            this.parent = parent;
            output = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) { AutoFlush = true };
            proc = Handle;
            var type = new WindowClass { Proc = proc, ClassName = ClassName };
            RegisterClassW(ref type);
            // a hidden tool window: it owns the popup menu and Windows' own dialogs, and is never seen
            window = CreateWindowExW(0x80 /* tool window */, ClassName, "", 0x80000000 /* popup */, 0, 0, 0, 0, 0, 0, 0, 0);
        }

        public int Run()
        {
            new Thread(Read) { IsBackground = true, Name = "requests" }.Start();
            if (parent != 0) new Thread(WatchParent) { IsBackground = true, Name = "app watch" }.Start();
            while (GetMessageW(out var message, 0, 0, 0) > 0)
            {
                TranslateMessage(ref message);
                DispatchMessageW(ref message);
            }
            return 0;
        }

        public void Dispose()
        {
            built?.Dispose();
            output.Dispose();
        }

        private void Read()
        {
            using var input = new StreamReader(Console.OpenStandardInput(), new UTF8Encoding(false));
            while (input.ReadLine() is { } line)
            {
                try
                {
                    if (JsonSerializer.Deserialize<HostRequest>(line) is not { } request) continue;
                    requests.Enqueue(request);
                    PostMessageW(window, WmApp, 0, 0);
                }
                catch (JsonException) { }
            }
            Ended();
        }

        /// <summary>
        /// The pipe to the app closes when the app ends — unless another process still holds its write end (a program the app started
        /// while the pipe was open can inherit it): so the helper also watches the app's process itself. Without this a helper outlived
        /// its app, windowless, and kept the installed files in use (Setup could not close it).
        /// </summary>
        private void WatchParent()
        {
            try
            {
                using var app = System.Diagnostics.Process.GetProcessById(parent);
                app.WaitForExit();
            }
            catch (Exception error) when (error is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception) { }
            Ended();
        }

        private int endedOnce;

        private void Ended()
        {
            if (Interlocked.Exchange(ref endedOnce, 1) != 0) return;
            // the app has gone; its Properties windows stay until they are closed
            while (!seams && OwnWindows().Count > 0) Thread.Sleep(500);
            PostMessageW(window, WmApp + 1, 0, 0);
        }

        private void Send(HostReply reply)
        {
            lock (writing)
            {
                try { output.WriteLine(JsonSerializer.Serialize(reply)); }
                catch (IOException) { }
            }
        }

        private nint Handle(nint hwnd, uint message, nint wParam, nint lParam)
        {
            try
            {
                switch (message)
                {
                    case WmApp:
                        Serve();
                        return 0;
                    case WmApp + 1:
                        if (tracking) EndMenu();
                        PostQuitMessage(0);
                        return 0;
                    case InitMenuPopup or DrawItem or MeasureItem or MenuChar:
                        // Windows' and other programs' submenus and drawn lines
                        if (built?.Shell is IContextMenu3 third && third.HandleMenuMsg2(message, wParam, lParam, out var result) >= 0)
                            return message == MenuChar ? result : message == InitMenuPopup ? 0 : 1;
                        if (message != MenuChar && built?.Shell is IContextMenu2 second && second.HandleMenuMsg(message, wParam, lParam) >= 0)
                            return message == InitMenuPopup ? 0 : 1;
                        break;
                }
            }
            catch (Exception error)
            {
                // nothing managed may unwind into Windows
                Console.Error.WriteLine(error);
            }
            return DefWindowProcW(hwnd, message, wParam, lParam);
        }

        private void Serve()
        {
            while (requests.TryPeek(out var next))
            {
                // while a menu is up only questions are answered; anything else closes it first
                if (tracking && next.Type is not ("windows" or "closewindows"))
                {
                    EndMenu();
                    return;
                }
                if (!requests.TryDequeue(out var request)) return;
                try { Serve(request); }
                catch (Exception error)
                {
                    Send(new HostReply("done", request.Seq) { Error = error.Message });
                }
            }
        }

        private void Serve(HostRequest request)
        {
            switch (request.Type)
            {
                case "menu" when request.Menu is { } menu:
                    built?.Dispose();
                    built = null;
                    built = Build(request);
                    Send(new HostReply("built", request.Seq)
                    {
                        Items = Outline(built, built.Menu, expand: !menu.Show, depth: 0),
                        Apps = built.Apps.Select(a => a.App).ToList(),
                        ShellLoaded = built.Shell != null,
                    });
                    if (menu.Show) Track(built, menu);
                    break;
                case "choose" when built is { } current && request.Choice is { } choice:
                    Choose(current, request.Seq, Find(current, current.Menu, choice, 0), choice.Run, shift: false);
                    break;
                case "cancel":
                    built?.Dispose();
                    built = null;
                    Send(new HostReply("done", request.Seq));
                    break;
                case "properties" when request.Paths is { Count: > 0 } paths:
                    Send(new HostReply("done", request.Seq) { Error = Properties(paths) });
                    break;
                case "windows":
                    Send(new HostReply("done", request.Seq) { Titles = OwnWindows().Select(w => w.Title).ToList() });
                    break;
                case "closewindows":
                    foreach (var (open, _) in OwnWindows()) PostMessageW(open, 0x10 /* WM_CLOSE */, 0, 0);
                    Send(new HostReply("done", request.Seq));
                    break;
                default:
                    Send(new HostReply("done", request.Seq) { Error = "There is no menu to choose from any more." });
                    break;
            }
        }

        // MARK: building

        private Built Build(HostRequest request)
        {
            var menu = request.Menu!;
            var result = new Built { Request = request, Menu = CreatePopupMenu() };
            if (seams && menu.Fault == "hang") Thread.Sleep(Timeout.Infinite);
            if (seams && menu.Fault == "crash") Environment.Exit(3);

            var next = FirstLine;
            Add(result, result.Menu, menu.Lines, ref next);
            if (!menu.Shell) return result;

            var lines = GetMenuItemCount(result.Menu);
            result.Shell = menu.Background
                ? ShellItems.BackgroundMenu(menu.Folder, window)
                : ShellItems.MenuFor(menu.Paths, window);
            if (result.Shell == null) return result;

            var flags = CmfExplore | (menu.Background ? 0 : CmfCanRename | CmfItemMenu) | (menu.Extended ? CmfExtendedVerbs : 0);
            if (result.Shell.QueryContextMenu(result.Menu, (uint)lines, FirstShell, LastShell, flags) < 0)
            {
                Marshal.FinalReleaseComObject(result.Shell);
                result.Shell = null;
                return result;
            }
            // lines the app has of its own
            for (var i = GetMenuItemCount(result.Menu) - 1; i >= lines; i--)
            {
                var info = Info(result.Menu, i);
                if (info.Type != MftSeparator && ContextMenuRules.Classify(Verb(result, info.Id), menu.Background, menu.Sidebar) == VerbKind.Remove)
                    DeleteMenu(result.Menu, (uint)i, MfByPosition);
            }
            Separate(result.Menu, lines);
            return result;
        }

        private void Add(Built result, nint menu, IReadOnlyList<MenuLine> lines, ref uint next)
        {
            foreach (var line in lines)
            {
                if (line.Id == null)
                {
                    Insert(menu, "", 0, 0, separator: true);
                    continue;
                }
                var state = (line.Enabled ? 0 : MfsGrayed) | (line.Checked ? MfsChecked : 0) | (line.IsDefault ? MfsDefault : 0);
                nint submenu = 0;
                if (line.Id == MenuLine.OpenWith) submenu = OpenWith(result);
                else if (line.Children != null)
                {
                    submenu = CreatePopupMenu();
                    Add(result, submenu, line.Children, ref next);
                }
                var id = next++;
                result.Lines[id] = line.Id;
                Insert(menu, line.Title, id, state, submenu);
            }
        }

        private nint OpenWith(Built result)
        {
            var submenu = CreatePopupMenu();
            var paths = result.Request.Menu!.Paths;
            try { result.Apps = OpenWithHandlers.ForFiles(paths); }
            catch (COMException) { }
            for (var i = 0; i < result.Apps.Count; i++)
            {
                var app = result.Apps[i].App;
                Insert(submenu, Escape(app.IsDefault ? app.Name + " (default)" : app.Name), FirstApp + (uint)i, 0);
            }
            // Windows' own picker takes one file at a time
            if (paths.Count == 1)
            {
                if (result.Apps.Count > 0) Insert(submenu, "", 0, 0, separator: true);
                Insert(submenu, "Choose another app", OtherApp, 0);
            }
            else if (result.Apps.Count == 0) Insert(submenu, "No app opens all of these files", 0, MfsGrayed);
            return submenu;
        }

        /// <summary>An ampersand in a name would be read as the key that chooses the line.</summary>
        private static string Escape(string name) => name.Replace("&", "&&");

        private static void Insert(nint menu, string title, uint id, uint state, nint submenu = 0, bool separator = false)
        {
            var text = Marshal.StringToHGlobalUni(title);
            var info = new MenuItemInfo
            {
                Size = (uint)Marshal.SizeOf<MenuItemInfo>(),
                Mask = separator ? MiimFtype : MiimString | MiimId | MiimState | (submenu != 0 ? MiimSubmenu : 0),
                Type = separator ? MftSeparator : 0,
                State = state,
                Id = id,
                SubMenu = submenu,
                TypeData = text,
            };
            InsertMenuItemW(menu, (uint)GetMenuItemCount(menu), true, ref info);
            Marshal.FreeHGlobal(text);
        }

        /// <summary>A separator between the app's lines and Windows', and never two in a row or one at an end.</summary>
        private static void Separate(nint menu, int at)
        {
            if (at > 0 && GetMenuItemCount(menu) > at && Info(menu, at).Type != MftSeparator)
            {
                var info = new MenuItemInfo { Size = (uint)Marshal.SizeOf<MenuItemInfo>(), Mask = MiimFtype, Type = MftSeparator };
                InsertMenuItemW(menu, (uint)at, true, ref info);
            }
            var previous = true;
            for (var i = 0; i < GetMenuItemCount(menu); i++)
            {
                var separator = Info(menu, i).Type == MftSeparator;
                if (separator && previous) DeleteMenu(menu, (uint)i--, MfByPosition);
                previous = separator;
            }
            var count = GetMenuItemCount(menu);
            if (count > 0 && Info(menu, count - 1).Type == MftSeparator) DeleteMenu(menu, (uint)count - 1, MfByPosition);
        }

        // MARK: reading

        private static MenuItemInfo Info(nint menu, int index)
        {
            var info = new MenuItemInfo { Size = (uint)Marshal.SizeOf<MenuItemInfo>(), Mask = MiimFtype | MiimState | MiimId | MiimSubmenu };
            GetMenuItemInfoW(menu, (uint)index, true, ref info);
            info.Type &= MftSeparator;
            return info;
        }

        private static string Title(nint menu, int index)
        {
            var info = new MenuItemInfo { Size = (uint)Marshal.SizeOf<MenuItemInfo>(), Mask = MiimString };
            if (!GetMenuItemInfoW(menu, (uint)index, true, ref info) || info.Length == 0) return "";
            var length = (int)info.Length + 1;
            var text = Marshal.AllocHGlobal(length * 2);
            try
            {
                info.TypeData = text;
                info.Length = (uint)length;
                if (!GetMenuItemInfoW(menu, (uint)index, true, ref info)) return "";
                var title = Marshal.PtrToStringUni(text) ?? "";
                // without the shortcut after a tab and the "&" that marks a key
                return title.Split('\t')[0].Replace("&&", "\u0001").Replace("&", "").Replace("\u0001", "&");
            }
            finally { Marshal.FreeHGlobal(text); }
        }

        private static string Verb(Built of, uint id)
        {
            if (of.Shell == null || id < FirstShell || id > LastShell) return "";
            var text = Marshal.AllocHGlobal(1024 * 2);
            try
            {
                Marshal.WriteInt16(text, 0);
                return of.Shell.GetCommandString((nint)(id - FirstShell), GcsVerbW, 0, text, 1023) == 0
                    ? Marshal.PtrToStringUni(text) ?? ""
                    : "";
            }
            catch (Exception error) when (error is COMException or NotImplementedException or ArgumentException) { return ""; }
            finally { Marshal.FreeHGlobal(text); }
        }

        /// <summary>The menu as data. With <paramref name="expand"/>, submenus are filled first, as opening them would.</summary>
        private List<MenuItemView> Outline(Built of, nint menu, bool expand, int depth)
        {
            var items = new List<MenuItemView>();
            for (var i = 0; i < GetMenuItemCount(menu); i++)
            {
                var info = Info(menu, i);
                if (info.Type == MftSeparator)
                {
                    items.Add(new MenuItemView("", "") { Separator = true });
                    continue;
                }
                List<MenuItemView>? children = null;
                if (info.SubMenu != 0 && depth < 2)
                {
                    if (expand) SendMessageW(window, InitMenuPopup, info.SubMenu, i);
                    children = Outline(of, info.SubMenu, expand, depth + 1);
                }
                var id = of.Lines.TryGetValue(info.Id, out var line) ? line
                    : info.Id == OtherApp ? "openwith.other"
                    : info.Id >= FirstApp && info.Id < FirstApp + of.Apps.Count ? "openwith.app:" + (info.Id - FirstApp)
                    : "";
                items.Add(new MenuItemView(id, Title(menu, i), Verb(of, info.Id))
                {
                    Enabled = (info.State & MfsGrayed) == 0,
                    Checked = (info.State & MfsChecked) != 0,
                    IsDefault = (info.State & MfsDefault) != 0,
                    Submenu = info.SubMenu != 0,
                    Children = children,
                });
            }
            return items;
        }

        private static uint Find(Built of, nint menu, MenuChoice choice, int depth)
        {
            for (var i = 0; i < GetMenuItemCount(menu); i++)
            {
                var info = Info(menu, i);
                if (info.Type == MftSeparator || (info.State & MfsGrayed) != 0) continue;
                if (info.SubMenu != 0)
                {
                    if (depth < 2 && Find(of, info.SubMenu, choice, depth + 1) is var found and not 0) return found;
                    continue;
                }
                if (choice.Verb != null && Verb(of, info.Id).Equals(choice.Verb, StringComparison.OrdinalIgnoreCase)) return info.Id;
                if (choice.Id == null) continue;
                if (of.Lines.TryGetValue(info.Id, out var line) && line == choice.Id) return info.Id;
                if (choice.Id == "openwith.other" && info.Id == OtherApp) return info.Id;
                if (choice.Id == "openwith.app:" + ((long)info.Id - FirstApp)) return info.Id;
            }
            return 0;
        }

        // MARK: showing and choosing

        private void Track(Built menu, MenuRequest request)
        {
            Theme(request.Dark);
            var attachedTo = TakeForeground(request);
            tracking = true;
            var shift = false;
            int chosen;
            try
            {
                chosen = TrackPopupMenuEx(menu.Menu, TpmRightButton | TpmReturnCmd, request.X, request.Y, window, 0);
                shift = GetKeyState(0x10 /* VK_SHIFT */) < 0;
            }
            finally
            {
                tracking = false;
                if (attachedTo != 0) AttachThreadInput(GetCurrentThreadId(), attachedTo, false);
                ShowWindow(window, 0 /* SW_HIDE */);
            }
            PostMessageW(window, 0, 0, 0);
            if (built == menu) Choose(menu, menu.Request.Seq, (uint)chosen, run: true, shift);
            PostMessageW(window, WmApp, 0, 0);
        }

        /// <summary>
        /// The menu only sees a click outside it, Esc and a change of window while its owner is the foreground window. A hidden window
        /// of a helper cannot be brought forward on a promise alone, so it is shown (1 pixel, no taskbar button, no picture) at the
        /// pointer and the helper shares the input of the thread that has the keyboard now. Returns that thread, to let go of.
        /// </summary>
        private uint TakeForeground(MenuRequest request)
        {
            uint attachedTo = 0;
            var front = GetForegroundWindow();
            if (front != 0)
            {
                var thread = GetWindowThreadProcessId(front, out _);
                if (thread != 0 && thread != GetCurrentThreadId() && AttachThreadInput(GetCurrentThreadId(), thread, true)) attachedTo = thread;
            }
            // topmost, no activation yet: SWP_NOSIZE would keep 0 x 0, so it gets its pixel
            SetWindowPos(window, -1 /* HWND_TOPMOST */, request.X, request.Y, 1, 1, 0x0040 /* SWP_SHOWWINDOW */);
            SetForegroundWindow(window);
            SetActiveWindow(window);
            return attachedTo;
        }

        private void Choose(Built menu, int seq, uint id, bool run, bool shift)
        {
            var request = menu.Request.Menu!;
            var reply = new HostReply("chosen", seq) { Kind = "none", Shift = shift };
            if (menu.Lines.TryGetValue(id, out var line)) reply = reply with { Kind = "app", Id = line };
            else if (id == OtherApp) reply = reply with { Kind = "openwith", Id = "openwith.other" };
            else if (id >= FirstApp && id < FirstApp + menu.Apps.Count)
                reply = reply with { Kind = "openwith", Id = menu.Apps[(int)(id - FirstApp)].App.Id };
            else if (id >= FirstShell && id <= LastShell && menu.Shell != null)
            {
                var verb = Verb(menu, id);
                var kind = ContextMenuRules.Classify(verb, request.Background, request.Sidebar);
                reply = reply with { Kind = kind == VerbKind.App ? "verb" : "windows", Verb = verb };
            }

            // the app takes the keyboard back for what it does itself; what Windows starts takes it on its own
            if (reply.Kind is "app" or "verb" or "none") GiveBack(request);
            Send(reply);
            if (!run) return;
            string? error;
            try
            {
                if (reply.Kind == "windows") error = Invoke(menu.Shell!, id, request);
                else if (id == OtherApp) error = ChooseApp(request.Paths[0]);
                else if (reply.Kind == "openwith") error = Start(menu.Apps[(int)(id - FirstApp)], request.Paths);
                else return;
            }
            catch (COMException failure) { error = failure.Message; }
            // nothing came up to take the keyboard: it goes back to the app
            Task.Delay(700).ContinueWith(_ => GiveBack(request));
            Send(new HostReply("done", seq) { Error = error, Verb = reply.Verb, Kind = reply.Kind });
        }

        private void GiveBack(MenuRequest request)
        {
            if (request.AppWindow != 0 && GetForegroundWindow() == window) SetForegroundWindow((nint)request.AppWindow);
        }

        private string? Invoke(IContextMenu shell, uint id, MenuRequest request)
        {
            var folder = request.Folder.Length > 0 ? request.Folder : null;
            var info = new InvokeInfo
            {
                Size = Marshal.SizeOf<InvokeInfo>(),
                // unicode strings, and where the pointer was
                Mask = 0x4000 | 0x20000000,
                Window = window,
                Verb = (nint)(id - FirstShell),
                VerbW = (nint)(id - FirstShell),
                Directory = folder,
                DirectoryW = folder,
                Show = 1,
                X = request.X,
                Y = request.Y,
            };
            return Failure(shell.InvokeCommand(ref info));
        }

        /// <summary>A sentence for a failed call; the person's own "Cancel" is no failure.</summary>
        private static string? Failure(int result) =>
            result >= 0 || result == unchecked((int)0x800704C7) ? null : Marshal.GetExceptionForHR(result)?.Message;

        private static string? Start(OpenWithHandlers.Found app, IReadOnlyList<string> paths)
        {
            var data = ShellItems.UIObject(paths, ShellItems.DataObjectId, 0);
            if (data == 0) return "Windows could not hand these files to the app.";
            try { return Failure(app.Handler.Invoke(data)); }
            finally { Marshal.Release(data); }
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct OpenAsInfo
        {
            [MarshalAs(UnmanagedType.LPWStr)] public string File;
            [MarshalAs(UnmanagedType.LPWStr)] public string? Class;
            public int Flags;
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern int SHOpenWithDialog(nint parent, ref OpenAsInfo info);

        private string? ChooseApp(string path)
        {
            // open the file with the chosen app; "always use this app" is the person's own tick
            var info = new OpenAsInfo { File = path, Flags = 0x1 | 0x4 };
            return Failure(SHOpenWithDialog(window, ref info));
        }

        private string? Properties(IReadOnlyList<string> paths)
        {
            SetForegroundWindow(window);
            const string missing = "Windows could not show the properties.";
            if (!ContextMenuRules.ShellCanName(paths)) return missing;
            if (paths.Count == 1) return SHObjectProperties(window, 0x2 /* a path */, paths[0], null) ? null : missing;
            var data = ShellItems.UIObject(paths, ShellItems.DataObjectId, window);
            if (data == 0) return missing;
            try { return SHMultiFileProperties(data, 0) >= 0 ? null : missing; }
            finally { Marshal.Release(data); }
        }

        private static List<(nint Window, string Title)> OwnWindows()
        {
            var found = new List<(nint, string)>();
            EnumWindows((open, _) =>
            {
                GetWindowThreadProcessId(open, out var process);
                if (process != Environment.ProcessId || !IsWindowVisible(open)) return true;
                var title = new char[512];
                var length = GetWindowTextW(open, title, title.Length);
                if (length > 0) found.Add((open, new string(title, 0, length)));
                return true;
            }, 0);
            return found;
        }

        /// <summary>Windows 10 has no documented way to a dark popup menu; these two uxtheme ordinals are what Explorer uses.</summary>
        private static void Theme(bool dark)
        {
            if (Environment.OSVersion.Version.Build < 18362) return;
            var library = LoadLibraryW("uxtheme.dll");
            if (library == 0) return;
            var preferred = GetProcAddress(library, 135);
            var flush = GetProcAddress(library, 136);
            if (preferred == 0 || flush == 0) return;
            Marshal.GetDelegateForFunctionPointer<SetMode>(preferred)(dark ? 2 : 3);
            Marshal.GetDelegateForFunctionPointer<Flush>(flush)();
        }

        private delegate int SetMode(int mode);
        private delegate void Flush();

        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern nint SendMessageW(nint window, uint message, nint wParam, nint lParam);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowTextW(nint window, [Out] char[] text, int count);
    }
}
