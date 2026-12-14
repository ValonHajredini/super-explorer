using System.Windows.Automation;

namespace SuperExplorer.E2EKit;

/// <summary>Windows' own dialogs (a name clash of a copy): windows of the app's process that the app did not draw.</summary>
public sealed partial class SuperExplorerApp
{
    /// <summary>
    /// Waits for an element named <paramref name="name"/> (the start of it) in any window of the app under test, its own dialogs
    /// included, and presses it through UI Automation: no mouse, no keyboard.
    /// </summary>
    public async Task PressInDialogAsync(string name, TimeSpan? timeout = null)
    {
        var until = DateTime.UtcNow + (timeout ?? TimeSpan.FromSeconds(15));
        while (DateTime.UtcNow < until)
        {
            EnsureRunning();
            try
            {
                var mine = new PropertyCondition(AutomationElement.ProcessIdProperty, ProcessId);
                foreach (AutomationElement top in AutomationElement.RootElement.FindAll(TreeScope.Children, mine))
                    foreach (AutomationElement found in top.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                        if (found.Current.Name.StartsWith(name, StringComparison.OrdinalIgnoreCase)
                            && found.TryGetCurrentPattern(InvokePattern.Pattern, out var pattern))
                        {
                            ((InvokePattern)pattern).Invoke();
                            return;
                        }
            }
            catch (ElementNotAvailableException) { } // the window changed while it was read
            await Task.Delay(100);
        }
        throw new E2EException($"No dialog with \"{name}\" appeared." + LogTail());
    }
}
