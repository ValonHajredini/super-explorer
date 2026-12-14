using System.Windows.Automation;
using Windows.Win32;
using Windows.Win32.Foundation;

namespace SuperExplorer.E2EKit;

/// <summary>
/// More of UI Automation's own patterns, and keys posted into the app's input window: neither sends input, so neither takes the
/// keyboard or the mouse from whoever sits at the PC.
/// </summary>
public sealed partial class SuperExplorerApp
{
    /// <summary>
    /// Presses a navigation key ("home", "end", "up", "down") in the app under test, and only there: the message is posted into the
    /// app's own input window. Modifiers cannot be held this way: <see cref="KeyAsync"/> does that, with the real keyboard.
    /// </summary>
    public unsafe void PostKey(string name)
    {
        EnsureRunning();
        HWND input = default;
        PInvoke.EnumChildWindows((HWND)window, (child, _) =>
        {
            var text = stackalloc char[128];
            var length = PInvoke.GetClassName(child, text, 128);
            if (new string(text, 0, length) == "InputSiteWindowClass") input = child;
            return input.IsNull;
        }, 0);
        if (input.IsNull) throw new E2EException("The app has no input window to send a key to.");
        var key = (nuint)(uint)RealInput.Key(name);
        // key down and up, with the "extended key" bit the navigation keys carry
        PInvoke.PostMessage(input, 0x100, key, 0x01000001);
        PInvoke.PostMessage(input, 0x101, key, unchecked((nint)0xC1000001));
    }

    private T Pattern<T>(string id, AutomationPattern pattern) where T : BasePattern =>
        Find(id).TryGetCurrentPattern(pattern, out var found) ? (T)found : throw new E2EException($"\"{id}\" has no {pattern.ProgrammaticName}.");

    /// <summary>Adds a row to the selection, as Ctrl+click does.</summary>
    public void AddToSelection(string id) => Pattern<SelectionItemPattern>(id, SelectionItemPattern.Pattern).AddToSelection();

    public void RemoveFromSelection(string id) => Pattern<SelectionItemPattern>(id, SelectionItemPattern.Pattern).RemoveFromSelection();

    /// <summary>Opens a submenu, or what a button drops down.</summary>
    public async Task ExpandAsync(string id)
    {
        await WaitForElementAsync(id);
        Pattern<ExpandCollapsePattern>(id, ExpandCollapsePattern.Pattern).Expand();
    }

    public void SetRange(string id, double value) => Pattern<RangeValuePattern>(id, RangeValuePattern.Pattern).SetValue(value);

    public double Range(string id) => Pattern<RangeValuePattern>(id, RangeValuePattern.Pattern).Current.Value;

    public void SetText(string id, string text) => Pattern<ValuePattern>(id, ValuePattern.Pattern).SetValue(text);

    /// <summary>What a text box holds.</summary>
    public string Value(string id) => Pattern<ValuePattern>(id, ValuePattern.Pattern).Current.Value;

    /// <summary>
    /// Finds a text box once and hands back what types into it. For measurements: finding an element walks the app's tree on its
    /// UI thread, which in a very big list takes long enough to count as a stall of its own.
    /// </summary>
    public Action<string> TextSetter(string id) => Pattern<ValuePattern>(id, ValuePattern.Pattern).SetValue;

    /// <summary>Finds a button once and hands back what presses it (see <see cref="TextSetter"/>).</summary>
    public Action Presser(string id) => Pattern<InvokePattern>(id, InvokePattern.Pattern).Invoke;

    public string HelpText(string id) => Find(id).Current.HelpText;

    /// <summary>Scrolls to a share of the whole, 0 to 100.</summary>
    public void ScrollTo(string id, double percent) =>
        Pattern<ScrollPattern>(id, ScrollPattern.Pattern).SetScrollPercent(ScrollPattern.NoScroll, percent);

    public double ScrollPercent(string id) => Pattern<ScrollPattern>(id, ScrollPattern.Pattern).Current.VerticalScrollPercent;
}
