using System.Diagnostics;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Gdi;
using Windows.Win32.Storage.Xps;

namespace SuperExplorer.E2EKit;

/// <summary>
/// One running copy of the built app, started on fixture folders and driven from outside through UI Automation (what Narrator uses).
/// It needs no focus and sends no input, so it cannot touch another window. This is the w_02 stand-in: the in-process driver of
/// w_03 replaces the plumbing, the shape (launch, wait, elements, invoke, screenshot, quit) stays.
/// </summary>
public sealed class SuperExplorerApp : IAsyncDisposable
{
    private readonly Process process;
    private readonly List<Fixture> ownFixtures = [];
    private nint window;
    private bool hasQuit;

    /// <summary>The app's process id — the only process this class ever ends.</summary>
    public int ProcessId => process.Id;
    public string UserData { get; }
    public string Home { get; }

    private SuperExplorerApp(Process process, string home, string userData)
    {
        this.process = process;
        Home = home;
        UserData = userData;
    }

    /// <summary>
    /// Starts the app. Folders that are not given are fresh fixtures (removed by <see cref="QuitAsync"/>): the home folder, the settings
    /// folder and an EMPTY drives folder, so nothing of the developer's machine is ever listed. The appearance is pinned.
    /// </summary>
    public static async Task<SuperExplorerApp> LaunchAsync(
        string startPath, string? home = null, string? userData = null, string appearance = "light",
        IReadOnlyDictionary<string, string>? env = null, TimeSpan? timeout = null)
    {
        var own = new List<Fixture>();
        if (home == null) { var f = Fixture.MakeHome(); own.Add(f); home = f.Path; }
        if (userData == null) { var f = Fixture.Make(prefix: "se-userdata"); own.Add(f); userData = f.Path; }
        var drives = Fixture.Make(prefix: "se-drives");
        own.Add(drives);

        var start = new ProcessStartInfo(AppLocator.AppPath()) { UseShellExecute = false };
        start.Environment["SE_E2E"] = "1";
        start.Environment["SE_START_PATH"] = startPath;
        start.Environment["SE_HOME"] = home;
        start.Environment["SE_USER_DATA"] = userData;
        start.Environment["SE_APPEARANCE"] = appearance;
        start.Environment["SE_VOLUMES_DIR"] = drives.Path;
        foreach (var (key, value) in env ?? new Dictionary<string, string>()) start.Environment[key] = value;

        var process = Process.Start(start) ?? throw new E2EException("The app did not start.");
        var app = new SuperExplorerApp(process, home, userData);
        app.ownFixtures.AddRange(own);
        try
        {
            await app.WaitForWindowAsync(timeout ?? TimeSpan.FromSeconds(30));
        }
        catch
        {
            await app.QuitAsync();
            throw;
        }
        return app;
    }

    /// <summary>Launches, runs <paramref name="body"/>, and always quits.</summary>
    public static async Task WithAppAsync(
        string startPath, Func<SuperExplorerApp, Task> body, string? home = null, string? userData = null,
        string appearance = "light", IReadOnlyDictionary<string, string>? env = null)
    {
        var app = await LaunchAsync(startPath, home, userData, appearance, env);
        try { await body(app); }
        finally { await app.QuitAsync(); }
    }

    private async Task WaitForWindowAsync(TimeSpan timeout)
    {
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < timeout)
        {
            if (process.HasExited) throw new E2EException($"The app ended while starting (exit code {process.ExitCode}).{LogTail()}");
            process.Refresh();
            if (process.MainWindowHandle != 0)
            {
                window = process.MainWindowHandle;
                return;
            }
            await Task.Delay(100);
        }
        throw new E2EException($"The app showed no window within {timeout.TotalSeconds:0} s.{LogTail()}");
    }

    /// <summary>The window's title bar text.</summary>
    public string WindowTitle
    {
        get
        {
            process.Refresh();
            return process.MainWindowTitle;
        }
    }

    // MARK: reading the UI

    /// <summary>The window's UI Automation tree, flattened in tree order. A virtualised list reports the rows it has on screen.</summary>
    public IReadOnlyList<UIElement> Elements()
    {
        EnsureRunning();
        var request = new CacheRequest { TreeScope = TreeScope.Element | TreeScope.Descendants, AutomationElementMode = AutomationElementMode.Full };
        request.Add(AutomationElement.AutomationIdProperty);
        request.Add(AutomationElement.NameProperty);
        request.Add(AutomationElement.ControlTypeProperty);
        request.Add(AutomationElement.IsEnabledProperty);
        request.Add(AutomationElement.BoundingRectangleProperty);
        request.Add(SelectionItemPattern.IsSelectedProperty);
        request.Add(TogglePattern.ToggleStateProperty);
        var found = new List<UIElement>();
        using (request.Activate())
        {
            var root = AutomationElement.FromHandle(window);
            Flatten(root, 0, found);
        }
        return found;
    }

    private static void Flatten(AutomationElement element, int depth, List<UIElement> into)
    {
        var selected = element.GetCachedPropertyValue(SelectionItemPattern.IsSelectedProperty, true);
        var toggled = element.GetCachedPropertyValue(TogglePattern.ToggleStateProperty, true);
        var bounds = element.GetCachedPropertyValue(AutomationElement.BoundingRectangleProperty, true);
        into.Add(new UIElement(
            element.Cached.AutomationId ?? "", element.Cached.Name ?? "",
            element.Cached.ControlType?.ProgrammaticName.Replace("ControlType.", "") ?? "",
            element.Cached.IsEnabled, selected is true, toggled is ToggleState state ? state == ToggleState.On : null,
            bounds is Rect rect ? rect : Rect.Empty, depth));
        foreach (AutomationElement child in element.CachedChildren) Flatten(child, depth + 1, into);
    }

    public UIElement? Element(string id) => Elements().WithId(id);

    /// <summary>Polls the UI until <paramref name="condition"/> holds (never sleep in a test: wait for what you expect).</summary>
    public async Task<IReadOnlyList<UIElement>> WaitUntilAsync(
        string what, Func<IReadOnlyList<UIElement>, bool> condition, TimeSpan? timeout = null)
    {
        var limit = timeout ?? TimeSpan.FromSeconds(10);
        var clock = Stopwatch.StartNew();
        IReadOnlyList<UIElement> last = [];
        Exception? lastError = null;
        while (true)
        {
            try
            {
                last = Elements();
                if (condition(last)) return last;
            }
            catch (Exception error) when (error is ElementNotAvailableException or InvalidOperationException or System.Runtime.InteropServices.COMException)
            {
                lastError = error; // the tree changed under the walk: look again
            }
            if (clock.Elapsed > limit) break;
            await Task.Delay(100);
        }
        var rows = string.Join(", ", last.EntryNames());
        throw new E2EException(
            $"Timed out after {limit.TotalSeconds:0} s waiting for: {what}. Title: \"{WindowTitle}\". Rows: [{rows}]. " +
            $"Status: \"{last.Text("status.item-count")}\". Message: \"{last.Text("pane.message")}\".{(lastError != null ? " Last error: " + lastError.Message : "")}{LogTail()}");
    }

    public async Task<UIElement> WaitForElementAsync(string id, TimeSpan? timeout = null) =>
        (await WaitUntilAsync($"element {id}", els => els.WithId(id) != null, timeout)).WithId(id)!;

    // MARK: acting (UI Automation patterns — what Narrator's "activate" does; no mouse, no keyboard, no focus)

    private AutomationElement Find(string id) =>
        AutomationElement.FromHandle(window).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id))
        ?? throw new E2EException($"No element with the automation id \"{id}\".");

    /// <summary>Activates the element: a button is pressed, a toggle flips, a list row is opened (as a double-click or Enter opens it).</summary>
    public async Task InvokeAsync(string id)
    {
        await WaitForElementAsync(id);
        var element = Find(id);
        if (element.TryGetCurrentPattern(InvokePattern.Pattern, out var invoke)) ((InvokePattern)invoke).Invoke();
        else if (element.TryGetCurrentPattern(TogglePattern.Pattern, out var toggle)) ((TogglePattern)toggle).Toggle();
        else throw new E2EException($"\"{id}\" can be neither invoked nor toggled.");
    }

    /// <summary>Selects the element (a list row, a sidebar row) the way a single click does.</summary>
    public async Task SelectAsync(string id)
    {
        await WaitForElementAsync(id);
        var element = Find(id);
        if (element.TryGetCurrentPattern(SelectionItemPattern.Pattern, out var select)) ((SelectionItemPattern)select).Select();
        else throw new E2EException($"\"{id}\" cannot be selected.");
    }

    // MARK: screenshot

    /// <summary>
    /// Saves a PNG of the app's window — only that window, as the compositor draws it (<c>PrintWindow</c>), never the screen — to
    /// <c>windows/docs/screenshots/&lt;name&gt;.png</c>. Returns the path. UI Automation can report rows before the first frame is on
    /// screen, so a picture whose inside is one flat colour is taken again, and after 5 s is an error rather than a blank file.
    /// </summary>
    public string Screenshot(string name)
    {
        var clock = Stopwatch.StartNew();
        var (pixels, width, height) = Capture();
        while (IsBlank(pixels, width, height))
        {
            if (clock.Elapsed > TimeSpan.FromSeconds(5)) throw new E2EException("The window painted nothing within 5 s." + LogTail());
            Thread.Sleep(100);
            (pixels, width, height) = Capture();
        }

        var folder = AppLocator.ScreenshotFolder();
        Directory.CreateDirectory(folder);
        var path = Path.Combine(folder, name + ".png");
        var source = BitmapSource.Create(width, height, 96, 96, PixelFormats.Bgr32, null, pixels, width * 4);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(source));
        using (var file = File.Create(path)) encoder.Save(file);
        return path;
    }

    /// <summary>One flat colour everywhere below the title bar and inside the borders.</summary>
    private static bool IsBlank(byte[] pixels, int width, int height)
    {
        int first = -1;
        for (var y = height / 8; y < height - height / 8; y += 4)
            for (var x = width / 16; x < width - width / 16; x += 4)
            {
                var color = BitConverter.ToInt32(pixels, (y * width + x) * 4) & 0xFFFFFF;
                if (first < 0) first = color;
                else if (color != first) return false;
            }
        return true;
    }

    private unsafe (byte[] Pixels, int Width, int Height) Capture()
    {
        EnsureRunning();
        var hwnd = (HWND)window;
        PInvoke.GetWindowRect(hwnd, out var rect);
        int width = rect.right - rect.left, height = rect.bottom - rect.top;
        if (width <= 0 || height <= 0) throw new E2EException("The window has no size to take a picture of.");

        var pixels = new byte[width * height * 4];
        var screen = PInvoke.GetDC(HWND.Null);
        var memory = PInvoke.CreateCompatibleDC(screen);
        var bitmap = PInvoke.CreateCompatibleBitmap(screen, width, height);
        try
        {
            var previous = PInvoke.SelectObject(memory, bitmap);
            var drawn = PInvoke.PrintWindow(hwnd, memory, (PRINT_WINDOW_FLAGS)2 /* PW_RENDERFULLCONTENT */);
            PInvoke.SelectObject(memory, previous);
            if (!drawn) throw new E2EException("Windows could not draw the window into a picture.");
            var info = new BITMAPINFO();
            info.bmiHeader.biSize = (uint)sizeof(BITMAPINFOHEADER);
            info.bmiHeader.biWidth = width;
            info.bmiHeader.biHeight = -height; // top-down
            info.bmiHeader.biPlanes = 1;
            info.bmiHeader.biBitCount = 32;
            fixed (byte* p = pixels)
                PInvoke.GetDIBits(memory, bitmap, 0, (uint)height, p, &info, DIB_USAGE.DIB_RGB_COLORS);
        }
        finally
        {
            PInvoke.DeleteObject(bitmap);
            PInvoke.DeleteDC(memory);
            _ = PInvoke.ReleaseDC(HWND.Null, screen);
        }
        return (pixels, width, height);
    }

    // MARK: ending

    private void EnsureRunning()
    {
        if (process.HasExited) throw new E2EException($"The app is no longer running (exit code {process.ExitCode}).{LogTail()}");
    }

    /// <summary>The end of the app's own log (<c>&lt;user data&gt;\app.log</c>, written under <c>SE_E2E=1</c>) — a crash reason lands there.</summary>
    public string LogTail(int lines = 15)
    {
        try
        {
            var log = Path.Combine(UserData, "app.log");
            if (!File.Exists(log)) return "";
            using var stream = new FileStream(log, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            using var reader = new StreamReader(stream);
            var all = reader.ReadToEnd().Split('\n', StringSplitOptions.RemoveEmptyEntries);
            return "\nApp log:\n" + string.Join("\n", all.TakeLast(lines));
        }
        catch (IOException) { return ""; }
    }

    /// <summary>Every line of the app's log so far.</summary>
    public IReadOnlyList<string> LogLines()
    {
        var log = Path.Combine(UserData, "app.log");
        if (!File.Exists(log)) return [];
        using var stream = new FileStream(log, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd().Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(l => l.TrimEnd('\r')).ToList();
    }

    /// <summary>
    /// Closes the window as its close button does and waits for the process; one that does not go within 5 s is ended —
    /// by ITS OWN process id, never by name. Then the fixtures this launch made are removed.
    /// </summary>
    public async Task QuitAsync()
    {
        if (hasQuit) return;
        hasQuit = true;
        try
        {
            if (!process.HasExited)
            {
                if (window != 0) PInvoke.PostMessage((HWND)window, PInvoke.WM_CLOSE, 0, 0);
                using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(5));
                try { await process.WaitForExitAsync(limit.Token); }
                catch (OperationCanceledException) { }
                if (!process.HasExited)
                {
                    process.Kill();
                    await process.WaitForExitAsync();
                }
            }
        }
        finally
        {
            process.Dispose();
            foreach (var fixture in ownFixtures) fixture.Delete();
        }
    }

    public async ValueTask DisposeAsync() => await QuitAsync();
}
