using Windows.Win32;
using Windows.Win32.Foundation;

namespace SuperExplorer.E2EKit;

public sealed partial class SuperExplorerApp
{
    /// <summary>
    /// Saves a picture of the popup menu that <paramref name="processId"/> (the app's menu helper) shows now — only that menu,
    /// never the screen — to <c>windows/docs/screenshots/&lt;name&gt;.png</c>.
    /// </summary>
    public async Task<string> ScreenshotMenuAsync(int processId, string name)
    {
        for (var i = 0; i < 50; i++)
        {
            var menu = MenuWindow(processId);
            if (!menu.IsNull)
            {
                await Task.Delay(400); // the menu fades in
                return Save(name, () => Capture(menu));
            }
            await Task.Delay(100);
        }
        throw new E2EException($"Process {processId} shows no menu.");
    }

    private static unsafe HWND MenuWindow(int processId)
    {
        HWND found = default;
        PInvoke.EnumWindows((window, parameter) =>
        {
            uint owner = 0;
            _ = PInvoke.GetWindowThreadProcessId(window, &owner);
            if (owner != processId || !PInvoke.IsWindowVisible(window)) return true;
            var buffer = stackalloc char[16];
            var length = PInvoke.GetClassName(window, buffer, 16);
            if (new string(buffer, 0, length) != "#32768") return true;
            found = window;
            return false;
        }, default);
        return found;
    }
}
