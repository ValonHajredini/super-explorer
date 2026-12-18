using System.Diagnostics;
using System.Drawing;
using Windows.Win32.Foundation;
using Windows.Win32;

namespace SuperExplorer.E2EKit;

/// <summary><c>Back</c> and <c>Forward</c> are the two buttons on the side of a mouse.</summary>
public enum MouseButton { Left, Right, Back, Forward, Middle }

/// <summary>
/// Real clicks, keys and drags. Each call takes the machine's input lock, brings the app's window forward, sends, waits until the
/// app has taken it in, and gives the developer's window and pointer back. Wrap calls that belong together (open a menu, click its
/// line) in <see cref="WithInputAsync"/>, or the menu closes when the window loses the keyboard in between.
/// </summary>
public sealed partial class SuperExplorerApp
{
    private int inputDepth;
    private Point lastClick;
    private readonly Stopwatch sinceLastClick = new();

    /// <summary>Holds the input over several calls. Keep it short: it is the developer's mouse and keyboard too.</summary>
    public async Task WithInputAsync(Func<Task> body)
    {
        if (inputDepth > 0)
        {
            await body();
            return;
        }
        EnsureRunning();
        using var held = await InputLock.AcquireAsync();
        RealInput.UsePhysicalPixels();
        var (previous, cursor) = RealInput.Current();
        inputDepth++;
        try
        {
            if (!RealInput.Activate((HWND)window))
                throw new E2EException("The app's window could not be given the keyboard (is the screen locked, or an admin window in front?).");
            await SettleAsync();
            await body();
        }
        finally
        {
            inputDepth--;
            RealInput.UsePhysicalPixels();
            RealInput.Restore((HWND)window, previous, cursor);
        }
    }

    /// <summary>Waits until the app has taken in what was sent.</summary>
    private async Task SettleAsync()
    {
        await Task.Delay(80); // from SendInput to the app's queue
        await SendAsync("idle");
    }

    /// <summary>A click in the middle of the element with this automation id; waits for it to be there.</summary>
    public Task ClickAsync(string id, int count = 1, string modifiers = "", MouseButton button = MouseButton.Left) =>
        WithInputAsync(async () => await ClickPointAsync(await CentreAsync(id), count, modifiers, button));

    public Task DoubleClickAsync(string id) => ClickAsync(id, count: 2);

    public Task RightClickAsync(string id) => ClickAsync(id, button: MouseButton.Right);

    /// <summary>A click at a point of the window (pixels from its top-left corner, as <see cref="UIElement.Bounds"/>).</summary>
    public Task ClickAtAsync(double x, double y, int count = 1, string modifiers = "", MouseButton button = MouseButton.Left) =>
        WithInputAsync(() => ClickPointAsync(ToScreen(x, y), count, modifiers, button));

    private async Task<Point> CentreAsync(string id)
    {
        var elements = await WaitUntilAsync($"element {id} to click", els => els.WithId(id) is { Bounds.IsEmpty: false, IsEnabled: true });
        var bounds = elements.WithId(id)!.Bounds;
        return ToScreen(bounds.X + bounds.Width / 2, bounds.Y + bounds.Height / 2);
    }

    private async Task ClickPointAsync(Point point, int count, string modifiers, MouseButton button)
    {
        // a second, separate click on the same spot would arrive as a double-click
        var near = Math.Abs(point.X - lastClick.X) < 8 && Math.Abs(point.Y - lastClick.Y) < 8;
        var wait = RealInput.DoubleClickTime + TimeSpan.FromMilliseconds(50) - sinceLastClick.Elapsed;
        if (near && sinceLastClick.IsRunning && wait > TimeSpan.Zero) await Task.Delay(wait);

        RealInput.UsePhysicalPixels();
        RealInput.MoveTo(point);
        Guard(point);
        var held = Modifiers(modifiers);
        try
        {
            foreach (var key in held) RealInput.KeyEvent(RealInput.Key(key), down: true);
            for (var i = 0; i < count; i++)
            {
                RealInput.Button(button, down: true);
                RealInput.Button(button, down: false);
            }
            await SettleAsync(); // the modifiers stay down until the app has seen the click
        }
        finally
        {
            foreach (var key in held.Reverse()) RealInput.KeyEvent(RealInput.Key(key), down: false);
        }
        lastClick = point;
        sinceLastClick.Restart();
        await SettleAsync();
    }

    /// <summary>
    /// Press at one point of the window, move in <paramref name="steps"/> steps, release at the other (pixels from the window's
    /// top-left corner).
    /// </summary>
    public Task DragAsync(double fromX, double fromY, double toX, double toY, string modifiers = "", int steps = 8) =>
        WithInputAsync(async () =>
        {
            Point from = ToScreen(fromX, fromY), to = ToScreen(toX, toY);
            RealInput.MoveTo(from);
            Guard(from);
            Guard(to);
            var held = Modifiers(modifiers);
            var down = false;
            try
            {
                foreach (var key in held) RealInput.KeyEvent(RealInput.Key(key), down: true);
                RealInput.Button(MouseButton.Left, down: true);
                down = true;
                for (var i = 1; i <= steps; i++)
                {
                    await Task.Delay(30);
                    RealInput.UsePhysicalPixels();
                    RealInput.MoveTo(new Point(from.X + (to.X - from.X) * i / steps, from.Y + (to.Y - from.Y) * i / steps));
                }
                await SettleAsync();
            }
            finally
            {
                RealInput.UsePhysicalPixels();
                if (down) RealInput.Button(MouseButton.Left, down: false);
                foreach (var key in held.Reverse()) RealInput.KeyEvent(RealInput.Key(key), down: false);
            }
            await SettleAsync();
        });

    /// <summary>
    /// Presses the left button on the element and keeps it down until <paramref name="until"/> is done (a press-and-hold), then
    /// lets go where it is.
    /// </summary>
    public Task HoldAsync(string id, Func<Task> until) => WithInputAsync(async () =>
    {
        var point = await CentreAsync(id);
        RealInput.UsePhysicalPixels();
        RealInput.MoveTo(point);
        Guard(point);
        RealInput.Button(MouseButton.Left, down: true);
        try { await until(); }
        finally
        {
            RealInput.UsePhysicalPixels();
            RealInput.Button(MouseButton.Left, down: false);
        }
        lastClick = point;
        sinceLastClick.Restart();
        await SettleAsync();
    });

    /// <summary>A key or chord as commands spell it: <c>"enter"</c>, <c>"ctrl+h"</c>, <c>"shift+down"</c>, <c>"alt+up"</c>.</summary>
    public Task KeyAsync(string chord) => WithInputAsync(async () =>
    {
        var keys = chord.Split('+').Select(RealInput.Key).ToList();
        GuardKeyboard();
        try
        {
            foreach (var key in keys) RealInput.KeyEvent(key, down: true);
        }
        finally
        {
            foreach (var key in Enumerable.Reverse(keys)) RealInput.KeyEvent(key, down: false);
        }
        await SettleAsync();
    });

    /// <summary>Types text into whatever has the keyboard, a character at a time.</summary>
    public Task TypeAsync(string text) => WithInputAsync(async () =>
    {
        foreach (var character in text)
        {
            GuardKeyboard();
            RealInput.Character(character);
        }
        await SettleAsync();
    });

    private static string[] Modifiers(string modifiers) =>
        modifiers.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

    private void Guard(Point point)
    {
        if (!RealInput.Owns(process.Id, point))
            throw new E2EException($"Not clicking at {point}: another window is there (or the point is outside the app). In front: {RealInput.FrontOwner()}; the app under test is process {process.Id}.");
    }

    /// <summary>The window the keys go to when the app has to be brought forward (a window of its own, such as the viewer); null = the main window.</summary>
    public nint? KeyTarget { get; set; }

    private void GuardKeyboard()
    {
        // another program may have taken the keyboard since this input session began: ask for it back once, never type elsewhere
        var wanted = (HWND)(KeyTarget ?? window);
        if (!RealInput.HasKeyboard(process.Id) || (KeyTarget != null && PInvoke.GetForegroundWindow() != wanted)) RealInput.Activate(wanted);
        if (!RealInput.HasKeyboard(process.Id))
            throw new E2EException($"Not typing: another window took the keyboard ({RealInput.FrontOwner()}; the app is {process.Id}).");
    }
}
