using System.Diagnostics;
using System.Text.Json;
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
/// One running copy of the built app, started on fixture folders and driven from outside: its state, menu lines and commands through
/// the app's own test driver (a named pipe), its UI tree through UI Automation (what Narrator uses), real clicks and keys through
/// <c>SendInput</c> (<c>SuperExplorerApp.Input.cs</c>).
/// </summary>
public sealed partial class SuperExplorerApp : IAsyncDisposable
{
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private readonly Process process;
    private readonly List<Fixture> ownFixtures = [];
    private SlotLock? slot;
    private DriverClient? driver;
    private nint window;
    private bool hasQuit;

    /// <summary>The app's process id — the only process this class ever ends.</summary>
    public int ProcessId => process.Id;
    public string UserData { get; }
    public string Home { get; }
    /// <summary>The name of the pipe the app's driver listens on.</summary>
    public string PipeName { get; }

    private SuperExplorerApp(Process process, string home, string userData, string pipeName)
    {
        this.process = process;
        Home = home;
        UserData = userData;
        PipeName = pipeName;
    }

    /// <summary>
    /// Starts the app. Folders that are not given are fresh fixtures (removed by <see cref="QuitAsync"/>): the home folder, the settings
    /// folder and an EMPTY drives folder, so nothing of the developer's machine is ever listed. The appearance is pinned. The developer's
    /// own <c>SE_*</c> variables are not handed on. Waits for one of the machine's test slots first.
    /// </summary>
    public static async Task<SuperExplorerApp> LaunchAsync(
        string startPath, string? home = null, string? userData = null, string appearance = "light",
        IReadOnlyDictionary<string, string>? env = null, TimeSpan? timeout = null, IReadOnlyList<string>? args = null)
        => await LaunchAsync(startPath, home, userData, appearance, env, timeout, args, heldSlot: null);

    /// <summary>The launch itself; <paramref name="heldSlot"/> is a slot the caller took (a group of apps takes all of its slots first), which this launch gives back.</summary>
    private static async Task<SuperExplorerApp> LaunchAsync(
        string startPath, string? home, string? userData, string appearance,
        IReadOnlyDictionary<string, string>? env, TimeSpan? timeout, IReadOnlyList<string>? args, SlotLock? heldSlot)
    {
        var exe = AppLocator.AppPath();
        if (!AppLocator.HasTestSeams(exe))
        {
            heldSlot?.Dispose();
            throw new E2EException($"{exe} is a release build: it ignores SE_E2E and would open your real folders. Build with build.ps1 e2e.");
        }
        var slot = heldSlot ?? await SlotLock.AcquireAsync();
        var own = new List<Fixture>();
        SuperExplorerApp app;
        try
        {
            if (home == null) { var f = Fixture.MakeHome(); own.Add(f); home = f.Path; }
            if (userData == null) { var f = Fixture.Make(prefix: "se-userdata"); own.Add(f); userData = f.Path; }
            var drives = Fixture.Make(prefix: "se-drives");
            own.Add(drives);
            var pipe = $"se-e2e-{Guid.NewGuid():N}";

            var start = new ProcessStartInfo(exe) { UseShellExecute = false };
            foreach (var argument in args ?? []) start.ArgumentList.Add(argument);
            foreach (var inherited in start.Environment.Keys.Where(k => k.StartsWith("SE_", StringComparison.OrdinalIgnoreCase)).ToList())
                start.Environment.Remove(inherited);
            start.Environment["SE_E2E"] = "1";
            start.Environment["SE_E2E_SOCKET"] = pipe;
            start.Environment["SE_E2E_PARENT_PID"] = Environment.ProcessId.ToString();
            start.Environment["SE_START_PATH"] = startPath;
            start.Environment["SE_HOME"] = home;
            start.Environment["SE_USER_DATA"] = userData;
            start.Environment["SE_APPEARANCE"] = appearance;
            start.Environment["SE_VOLUMES_DIR"] = drives.Path;
            start.Environment["SE_LAUNCHER_DEFAULTS"] = "terminal"; // never the developer's own apps in a launcher bar or a screenshot
            foreach (var (key, value) in env ?? new Dictionary<string, string>()) start.Environment[key] = value;

            start.RedirectStandardError = true; // what a crash says (a stack overflow, a fail-fast) lands in <user data>\stderr.log
            var process = Process.Start(start) ?? throw new E2EException("The app did not start.");
            var stderrFile = System.IO.Path.Combine(userData, "stderr.log");
            process.ErrorDataReceived += (_, line) => { if (line.Data != null) try { File.AppendAllText(stderrFile, line.Data + "\n"); } catch (IOException) { } };
            process.BeginErrorReadLine();
            app = new SuperExplorerApp(process, home, userData, pipe) { slot = slot };
            app.ownFixtures.AddRange(own);
        }
        catch
        {
            foreach (var fixture in own) fixture.Delete();
            slot.Dispose();
            throw;
        }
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

    /// <summary>
    /// Several apps for one test, started together: all their slots are taken at once or none (see <see cref="SlotLock.AcquireManyAsync"/>),
    /// so two such tests running side by side never hold parts of each other's slots. Each app has its own home, user data and pipe
    /// unless <see cref="AppLaunch"/> names them; the developer's <c>SE_*</c> variables are not handed on. If one fails to start, the
    /// others are ended and every slot is given back.
    /// </summary>
    public static async Task<AppGroup> LaunchManyAsync(IReadOnlyList<AppLaunch> launches, TimeSpan? timeout = null)
    {
        if (launches.Count == 0) throw new ArgumentException("No app to launch.", nameof(launches));
        var slots = await SlotLock.AcquireManyAsync(launches.Count);
        var tasks = launches.Select((launch, i) => LaunchAsync(
            launch.StartPath, launch.Home, launch.UserData, launch.Appearance, launch.Env, timeout, launch.Args, slots[i])).ToList();
        try
        {
            await Task.WhenAll(tasks);
        }
        catch
        {
            foreach (var task in tasks.Where(t => t.IsCompletedSuccessfully)) await task.Result.QuitAsync();
            foreach (var task in tasks.Where(t => !t.IsCompleted)) { try { await task; } catch { } } // each gives its own slot back
            throw;
        }
        return new AppGroup(tasks.Select(t => t.Result).ToList());
    }

    /// <summary>Launches several apps together (<see cref="LaunchManyAsync"/>), runs <paramref name="body"/>, and always quits them all.</summary>
    public static async Task WithAppsAsync(IReadOnlyList<AppLaunch> launches, Func<AppGroup, Task> body)
    {
        await using var group = await LaunchManyAsync(launches);
        await body(group);
    }

    /// <summary>
    /// A second launch of the app, as Windows makes one when a folder is handed to it: the same user data folder, so it finds this
    /// app, hands over <paramref name="args"/> and ends. Returns its exit code (0 = the running app took them) and how long it ran.
    /// Only this launch's own process is ever waited for or ended.
    /// </summary>
    public async Task<(int ExitCode, TimeSpan Elapsed)> SecondLaunchAsync(
        IReadOnlyList<string> args, TimeSpan? timeout = null, IReadOnlyDictionary<string, string>? env = null)
    {
        var start = new ProcessStartInfo(AppLocator.AppPath()) { UseShellExecute = false };
        foreach (var argument in args) start.ArgumentList.Add(argument);
        foreach (var inherited in start.Environment.Keys.Where(k => k.StartsWith("SE_", StringComparison.OrdinalIgnoreCase)).ToList())
            start.Environment.Remove(inherited);
        start.Environment["SE_E2E"] = "1";
        start.Environment["SE_USER_DATA"] = UserData;
        start.Environment["SE_HOME"] = Home; // the second launch must name the same home as the app it hands over to
        if (env != null) foreach (var (name, value) in env) start.Environment[name] = value;
        var clock = Stopwatch.StartNew();
        using var second = Process.Start(start) ?? throw new E2EException("The second launch did not start.");
        using var limit = new CancellationTokenSource(timeout ?? TimeSpan.FromSeconds(30));
        try { await second.WaitForExitAsync(limit.Token); }
        catch (OperationCanceledException)
        {
            try { second.Kill(); } catch (InvalidOperationException) { }
            throw new E2EException("The second launch did not end: it was not handed over.");
        }
        return (second.ExitCode, clock.Elapsed);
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

    /// <summary>The window is there, the driver answers and the first folder has been listed.</summary>
    private async Task WaitForWindowAsync(TimeSpan timeout)
    {
        var clock = Stopwatch.StartNew();
        while (clock.Elapsed < timeout)
        {
            if (process.HasExited) { try { process.WaitForExit(2000); } catch (InvalidOperationException) { } await Task.Delay(200); throw new E2EException($"The app ended while starting (exit code {process.ExitCode}, 0x{process.ExitCode:X8}).{LogTail()}"); }
            process.Refresh();
            driver ??= await DriverClient.TryConnectAsync(PipeName);
            if (driver != null && process.MainWindowHandle != 0
                && await StateAsync(light: true) is { Windows.Count: > 0 } state && state.Pane.LoadState != "loading")
            {
                window = (nint)state.Window.Handle;
                return;
            }
            await Task.Delay(100);
        }
        throw new E2EException($"The app showed no window within {timeout.TotalSeconds:0} s.{LogTail()}");
    }

    /// <summary>
    /// Elements, clicks, keys and pictures are of this window from now on (the first one until then). Only a window of this app.
    /// </summary>
    public void UseWindow(WindowState of) => window = (nint)of.Handle;

    /// <summary>
    /// The same for a window that is not a browser window (the Settings window: <c>features.settings.windowHandle</c>), by its handle.
    /// </summary>
    public void UseWindowHandle(long handle) => window = (nint)handle;

    /// <summary>The window's title bar text.</summary>
    public string WindowTitle
    {
        get
        {
            process.Refresh();
            return process.MainWindowTitle;
        }
    }

    // MARK: the driver

    /// <summary>One request to the app's driver: a built-in command, or one a feature registered for tests.</summary>
    public Task<JsonElement> SendAsync(string cmd, IReadOnlyDictionary<string, object?>? parameters = null)
    {
        EnsureRunning();
        return driver!.SendAsync(cmd, parameters);
    }

    /// <summary>What the app says about itself. <paramref name="light"/> leaves out the names (huge folders).</summary>
    public async Task<AppState> StateAsync(bool light = false) =>
        (await SendAsync("state", new Dictionary<string, object?> { ["light"] = light })).Deserialize<AppState>(Json)!;

    /// <summary>Chooses a line of the menu bar (without opening the menu), or only asks about it.</summary>
    public async Task<MenuResult> MenuAsync(string[] path, bool perform = true) =>
        (await SendAsync("menu", new Dictionary<string, object?> { ["path"] = path, ["perform"] = perform })).Deserialize<MenuResult>(Json)!;

    /// <summary>Runs a command by id; false when it is unknown or disabled.</summary>
    public async Task<bool> CommandAsync(string commandId) =>
        (await SendAsync("command", new Dictionary<string, object?> { ["commandId"] = commandId })).GetProperty("performed").GetBoolean();

    /// <summary>Polls the app's state until <paramref name="condition"/> holds.</summary>
    public async Task<AppState> WaitUntilStateAsync(string what, Func<AppState, bool> condition, TimeSpan? timeout = null)
    {
        var limit = timeout ?? TimeSpan.FromSeconds(10);
        var clock = Stopwatch.StartNew();
        while (true)
        {
            var state = await StateAsync();
            if (condition(state)) return state;
            if (clock.Elapsed > limit)
                throw new E2EException(
                    $"Timed out after {limit.TotalSeconds:0} s waiting for: {what}. Folder: {state.Pane.Path}. " +
                    $"Selected: [{string.Join(", ", state.Pane.SelectedNames)}]. Focus: {state.Window.Focused}.{LogTail()}");
            await Task.Delay(50);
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
        RealInput.UsePhysicalPixels();
        PInvoke.GetWindowRect((HWND)window, out var frame);
        // a Chromium tree (the HTML preview's page) may change while it is walked: the managed client then throws; ask again
        for (var attempt = 0; ; attempt++)
        {
            try
            {
                found.Clear();
                using (request.Activate())
                {
                    var root = AutomationElement.FromHandle(window);
                    Flatten(root, 0, found, new Vector(frame.left, frame.top));
                }
                return found;
            }
            catch (IndexOutOfRangeException) when (attempt < 8) { Thread.Sleep(150); }
        }
    }

    private static void Flatten(AutomationElement element, int depth, List<UIElement> into, Vector origin)
    {
        var selected = element.GetCachedPropertyValue(SelectionItemPattern.IsSelectedProperty, true);
        var toggled = element.GetCachedPropertyValue(TogglePattern.ToggleStateProperty, true);
        var bounds = element.GetCachedPropertyValue(AutomationElement.BoundingRectangleProperty, true);
        into.Add(new UIElement(
            element.Cached.AutomationId ?? "", element.Cached.Name ?? "",
            element.Cached.ControlType?.ProgrammaticName.Replace("ControlType.", "") ?? "",
            element.Cached.IsEnabled, selected is true, toggled is ToggleState state ? state == ToggleState.On : null,
            bounds is Rect { IsEmpty: false } rect ? Rect.Offset(rect, -origin) : Rect.Empty, depth));
        foreach (AutomationElement child in element.CachedChildren) Flatten(child, depth + 1, into, origin);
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

    /// <summary>Pixels from the window's top-left corner → the screen.</summary>
    private System.Drawing.Point ToScreen(double x, double y)
    {
        RealInput.UsePhysicalPixels();
        PInvoke.GetWindowRect((HWND)window, out var frame);
        return new System.Drawing.Point(frame.left + (int)x, frame.top + (int)y);
    }

    // MARK: screenshot

    /// <summary>
    /// Saves a PNG of the app's window — only that window, as the compositor draws it (<c>PrintWindow</c>), never the screen — to
    /// <c>windows/docs/screenshots/&lt;name&gt;.png</c>. Returns the path. UI Automation can report rows before the first frame is on
    /// screen, so a picture whose inside is one flat colour is taken again, and after 5 s is an error rather than a blank file.
    /// </summary>
    public string Screenshot(string name) => Save(name, () => Capture((HWND)window));

    /// <summary>A picture of another window of the app (the viewer), by its handle.</summary>
    public string Screenshot(string name, nint handle) => Save(name, () => Capture((HWND)handle));

    private string Save(string name, Func<(byte[] Pixels, int Width, int Height)> capture)
    {
        var clock = Stopwatch.StartNew();
        var (pixels, width, height) = capture();
        while (IsBlank(pixels, width, height))
        {
            if (clock.Elapsed > TimeSpan.FromSeconds(5)) throw new E2EException("The window painted nothing within 5 s." + LogTail());
            Thread.Sleep(100);
            (pixels, width, height) = capture();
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

    private unsafe (byte[] Pixels, int Width, int Height) Capture(HWND hwnd)
    {
        EnsureRunning();
        RealInput.UsePhysicalPixels();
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
        // the app's own log and what it wrote to stderr (a crash, a fail-fast): a launch that fails must say why
        return TailOf("app.log", "App log", lines) + TailOf("stderr.log", "App stderr", lines);
    }

    private string TailOf(string file, string title, int lines)
    {
        try
        {
            var log = Path.Combine(UserData, file);
            if (!File.Exists(log)) return "";
            using var stream = new FileStream(log, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            using var reader = new StreamReader(stream);
            var all = reader.ReadToEnd().Split('\n', StringSplitOptions.RemoveEmptyEntries);
            return all.Length == 0 ? "" : $"\n{title}:\n" + string.Join("\n", all.TakeLast(lines));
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
    /// Asks the app to quit and waits for the process; one that does not go within 5 s is ended — by ITS OWN process id, never by
    /// name. Then the fixtures this launch made are removed and the test slot is given back.
    /// </summary>
    public async Task QuitAsync()
    {
        if (hasQuit) return;
        hasQuit = true;
        try
        {
            if (!process.HasExited)
            {
                try
                {
                    if (driver != null) await driver.SendAsync("quit");
                }
                catch (Exception error) when (error is E2EException or IOException) { }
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
            driver?.Dispose();
            process.Dispose();
            foreach (var fixture in ownFixtures) fixture.Delete();
            slot?.Dispose();
        }
    }

    public async ValueTask DisposeAsync() => await QuitAsync();
}
