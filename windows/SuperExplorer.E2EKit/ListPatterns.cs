using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;

namespace SuperExplorer.E2EKit;

/// <summary>What a test of a list needs beyond invoke and select: more of UI Automation's own patterns, so still no input is sent.</summary>
public static class ListPatterns
{
    public const int End = 0x23, Home = 0x24, Up = 0x26, Down = 0x28;

    private delegate bool EachWindow(nint window, nint parameter);
    [DllImport("user32.dll")] private static extern bool EnumChildWindows(nint parent, EachWindow each, nint parameter);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(nint window, StringBuilder name, int max);
    [DllImport("user32.dll")] private static extern bool PostMessage(nint window, uint message, nint key, nint detail);

    /// <summary>
    /// Presses a navigation key in the app under test, and only there: the message is posted into the app's own input window, so
    /// the real keyboard and whatever has the focus are untouched. Modifiers cannot be held this way.
    /// </summary>
    public static void PostKey(this SuperExplorerApp app, int key)
    {
        using var process = Process.GetProcessById(app.ProcessId);
        nint input = 0;
        EnumChildWindows(process.MainWindowHandle, (window, _) =>
        {
            var name = new StringBuilder(128);
            _ = GetClassName(window, name, name.Capacity);
            if (name.ToString() == "InputSiteWindowClass") input = window;
            return input == 0;
        }, 0);
        if (input == 0) throw new E2EException("The app has no input window to send a key to.");
        // key down and up, with the "extended key" bit the navigation keys carry
        PostMessage(input, 0x100, key, 0x01000001);
        PostMessage(input, 0x101, key, unchecked((nint)0xC1000001));
    }

    private static AutomationElement Find(SuperExplorerApp app, string id)
    {
        using var process = Process.GetProcessById(app.ProcessId);
        return AutomationElement.FromHandle(process.MainWindowHandle)
                   .FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id))
               ?? throw new E2EException($"No element with the automation id \"{id}\".");
    }

    private static T Pattern<T>(SuperExplorerApp app, string id, AutomationPattern pattern) where T : BasePattern =>
        Find(app, id).TryGetCurrentPattern(pattern, out var found) ? (T)found : throw new E2EException($"\"{id}\" has no {pattern.ProgrammaticName}.");

    /// <summary>Adds a row to the selection, as Ctrl+click does.</summary>
    public static void AddToSelection(this SuperExplorerApp app, string id) =>
        Pattern<SelectionItemPattern>(app, id, SelectionItemPattern.Pattern).AddToSelection();

    public static void RemoveFromSelection(this SuperExplorerApp app, string id) =>
        Pattern<SelectionItemPattern>(app, id, SelectionItemPattern.Pattern).RemoveFromSelection();

    /// <summary>Opens a submenu.</summary>
    public static async Task ExpandAsync(this SuperExplorerApp app, string id)
    {
        await app.WaitForElementAsync(id);
        Pattern<ExpandCollapsePattern>(app, id, ExpandCollapsePattern.Pattern).Expand();
    }

    public static void SetRange(this SuperExplorerApp app, string id, double value) =>
        Pattern<RangeValuePattern>(app, id, RangeValuePattern.Pattern).SetValue(value);

    public static double Range(this SuperExplorerApp app, string id) =>
        Pattern<RangeValuePattern>(app, id, RangeValuePattern.Pattern).Current.Value;

    public static void SetText(this SuperExplorerApp app, string id, string text) =>
        Pattern<ValuePattern>(app, id, ValuePattern.Pattern).SetValue(text);

    /// <summary>
    /// Finds a text box once and hands back what types into it. For measurements: finding an element walks the app's tree on its
    /// UI thread, which in a very big list takes long enough to count as a stall of its own.
    /// </summary>
    public static Action<string> TextSetter(this SuperExplorerApp app, string id) =>
        Pattern<ValuePattern>(app, id, ValuePattern.Pattern).SetValue;

    /// <summary>Finds a button once and hands back what presses it (see <see cref="TextSetter"/>).</summary>
    public static Action Presser(this SuperExplorerApp app, string id) =>
        Pattern<InvokePattern>(app, id, InvokePattern.Pattern).Invoke;

    public static string HelpText(this SuperExplorerApp app, string id) => Find(app, id).Current.HelpText;

    /// <summary>Scrolls to a share of the whole, 0 to 100.</summary>
    public static void ScrollTo(this SuperExplorerApp app, string id, double percent) =>
        Pattern<ScrollPattern>(app, id, ScrollPattern.Pattern).SetScrollPercent(ScrollPattern.NoScroll, percent);

    public static double ScrollPercent(this SuperExplorerApp app, string id) =>
        Pattern<ScrollPattern>(app, id, ScrollPattern.Pattern).Current.VerticalScrollPercent;
}
