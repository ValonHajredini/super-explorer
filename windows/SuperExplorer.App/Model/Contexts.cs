using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using SuperExplorer.App.Extensibility;
using SuperExplorer.App.Services;
using SuperExplorer.Core;

namespace SuperExplorer.App.Model;

/// <summary>One window: what contributions that build views and items are handed.</summary>
public sealed class WindowContext(BrowserModel model, AppRegistry registry, AppServices services)
{
    public BrowserModel Model { get; } = model;
    public AppRegistry Registry { get; } = registry;
    public AppServices Services { get; } = services;
    /// <summary>The window's content root, for dialogs; set once the window exists.</summary>
    public FrameworkElement? Root { get; set; }
    /// <summary>The status bar across the bottom of the tab; set before the status items are made.</summary>
    public Grid? StatusBar { get; set; }
    /// <summary>The window this tab is in; a tab dragged out gets a new context in its new window.</summary>
    public Features.Tabs.TabWindow? Host { get; set; }
    /// <summary>Where the preview pane docks, right of the panes (w_31); set before the overlays are made.</summary>
    public Grid? PreviewDock { get; set; }
    /// <summary>The whole file area (the panes and the preview pane): its width is what the preview pane's room is measured against.</summary>
    public FrameworkElement? ContentArea { get; set; }
    /// <summary>The preview pane was asked for in this tab although it has a terminal (the saved wish is left alone).</summary>
    public bool PreviewWithTerminal { get; set; }
    /// <summary>Gives the keyboard to the active pane's view (after typing in a bar).</summary>
    public Action? FocusActivePane { get; set; }
    /// <summary>What a pane with no rows says when something other than its folder is why (a search under way, or finding nothing); null = nothing special.</summary>
    public Func<PaneId, string?>? PaneNotice { get; set; }

    /// <summary>Something other than the selection changed what the commands say or allow (the launcher's apps): menus read them again.</summary>
    public event Action? CommandStateChanged;
    public void RaiseCommandStateChanged() { if (!closed) CommandStateChanged?.Invoke(); }

    private Action? closing;
    private bool closed;
    /// <summary>True once the tab is gone: its elements are dead and must not be touched by a callback that was already queued.</summary>
    public bool IsClosed => closed;

    /// <summary>
    /// Run when the tab goes (closed, dragged out, or with its window): what outlives the tab's elements — timers, events of
    /// app-wide stores — is let go of here. Elements are not told reliably: a tab that was never shown is never unloaded.
    /// </summary>
    public void WhenClosed(Action action)
    {
        if (closed) action();
        else closing += action;
    }

    public void Close()
    {
        if (closed) return;
        closed = true;
        closing?.Invoke();
        closing = null;
    }

    /// <summary>The context a command runs against (the active pane unless told otherwise).</summary>
    public CommandContext CommandContext(PaneId? pane = null) => new(this, pane ?? Model.ActivePane.Id);

    /// <summary>
    /// A dialog that owns the window is open (the command palette): no command acts on what is behind it — not by menu, key or
    /// the test driver. Whoever sets it clears it before it runs the command the user chose.
    /// </summary>
    public bool ModalOpen { get; set; }

    /// <summary>Runs a command by id if it is enabled.</summary>
    public Task RunAsync(string commandId, PaneId? pane = null)
    {
        if (ModalOpen) return Task.CompletedTask;
        var context = CommandContext(pane);
        return Registry.Commands[commandId] is { } command && command.IsEnabled(context) ? command.Run(context) : Task.CompletedTask;
    }

    /// <summary>A sentence the user has to see (something they asked for did not happen).</summary>
    public async Task TellAsync(string title, string message)
    {
        Services.Log.Write($"told: {title} {message}");
        if (Root?.XamlRoot is not { } xamlRoot) return;
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, RequestedTheme = Root.ActualTheme, Title = title, Content = message, CloseButtonText = "OK",
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(dialog, "dialog");
        try { await dialog.ShowAsync(); }
        catch (System.Runtime.InteropServices.COMException) { } // another dialog is already up: the log has the sentence
    }
}

/// <summary>What a view works for.</summary>
public sealed class PaneContext(WindowContext window, PaneId paneId)
{
    public WindowContext Window { get; } = window;
    public PaneId PaneId { get; } = paneId;
    public PaneState Pane => Window.Model.State.Pane(PaneId)!;
    public PaneEntries Entries => Window.Model.Entries(PaneId);
}

/// <summary>What a command runs against.</summary>
public sealed class CommandContext(WindowContext window, PaneId paneId)
{
    public WindowContext Window { get; } = window;
    public PaneId PaneId { get; } = paneId;
    public PaneState Pane => Window.Model.State.Pane(PaneId)!;
    public string Path => Pane.Path;
    /// <summary>The selected entries, in the order shown.</summary>
    public IReadOnlyList<FileEntry> Selection => Window.Model.SelectedEntries(PaneId);
}
