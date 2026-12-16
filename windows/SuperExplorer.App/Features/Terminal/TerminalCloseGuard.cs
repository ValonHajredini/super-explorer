using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Features.Terminal;

/// <summary>
/// Every way a terminal is ended from outside goes through here (a pane, a smaller layout, a tab, a window, the app): while it
/// runs something, the user is asked first. A second close while the question is up means "Close".
/// </summary>
internal static class TerminalCloseGuard
{
    private static ContentDialog? asking;
    private static TaskCompletionSource<bool>? answer;
    private static bool closing;

    /// <summary>A question is on screen, or still on its way out.</summary>
    public static bool IsAsking => asking != null;

    /// <summary>The terminals of these panes that are running something.</summary>
    public static IReadOnlyList<BusyTerminal> Busy(WindowContext window, IEnumerable<PaneId> panes)
    {
        var service = TerminalService.For(window.Services);
        return panes.Select(service.Find).Where(s => s is { Busy: true })
            .Select(s => new BusyTerminal(s!.Command, s.Folder)).ToList();
    }

    public static IEnumerable<PaneId> PanesOf(WindowContext window) => window.Model.State.Tabs.SelectMany(t => t.Panes).Select(p => p.Id);

    /// <summary>A question is on screen: another close means yes.</summary>
    public static bool Confirm()
    {
        if (asking == null) return false;
        if (closing) return false; // it has its answer and is only leaving the screen
        answer?.TrySetResult(true);
        asking.Hide();
        return true;
    }

    /// <summary>True when the terminals may be ended.</summary>
    public static async Task<bool> AllowAsync(WindowContext window, IReadOnlyList<BusyTerminal> busy)
    {
        if (busy.Count == 0) return true;
        if (Confirm()) return false; // the first question carries the yes on
        if (window.Root?.XamlRoot is not { } xamlRoot) return true;
        var question = CloseTerminalQuestion.For(busy);
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = window.Root.ActualTheme,
            Title = question.Title, Content = question.Message,
            PrimaryButtonText = "Close anyway", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close,
        };
        AutomationProperties.SetAutomationId(dialog, "dialog");
        window.Services.Log.Write($"asked: {question.Title} {question.Message}");
        closing = false;
        dialog.Closing += (_, _) => closing = true;
        var mine = answer = new TaskCompletionSource<bool>();
        asking = dialog;
        try
        {
            var result = await dialog.ShowAsync();
            mine.TrySetResult(result == ContentDialogResult.Primary);
        }
        catch (System.Runtime.InteropServices.COMException) { mine.TrySetResult(false); } // another dialog is up: nothing is ended
        finally { asking = null; }
        return await mine.Task;
    }
}
