using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Extensibility;

/// <summary>Where a command sits in the menu bar: the menu's title, then groups (a separator between them).</summary>
/// <remarks>Lines with the same <see cref="Submenu"/> sit together under it, where the first of them would be.</remarks>
public sealed record MenuPlacement(string Menu, int Group = 0, string? Submenu = null);

/// <summary>Something the user can do: it gets a menu line, a shortcut and a test handle from this one definition.</summary>
public sealed record Command(string Id, int Order, string Title, Func<CommandContext, Task> Run) : IContribution
{
    /// <summary>With a terminal active, a command about showing files runs for the file pane beside it (<see cref="TerminalRules"/>).</summary>
    public Func<CommandContext, Task> Run { get; init; } = context => Run(Shown(Id, context, make: true));

    private static CommandContext Shown(string id, CommandContext context, bool make)
    {
        if (context.Pane.ListsFolder || TerminalRules.TargetOf(id) != TerminalCommandTarget.FilePane) return context;
        var model = context.Window.Model;
        var pane = make ? model.FilePane(context.PaneId) : model.ActiveTab.FilePaneNear(context.PaneId) ?? context.PaneId;
        return new CommandContext(context.Window, pane);
    }

    public KeyChord? Keys { get; init; }
    public MenuPlacement? Menu { get; init; }
    /// <summary>Null = always enabled.</summary>
    public Func<CommandContext, bool>? When { get; init; }
    /// <summary>Null = the menu line has no check mark.</summary>
    public Func<CommandContext, bool>? Checked { get; init; }
    /// <summary>The key runs this only while the keyboard is in the file view (Enter in the sidebar or a menu is theirs).</summary>
    public bool KeysNeedFileFocus { get; init; }
    /// <summary>The key runs this also while a text field is being typed in (new tab, close tab).</summary>
    public bool KeysWorkInText { get; init; }

    /// <summary>The menu line's text for this window and pane (a line that names the app it opens); null = <see cref="Title"/>.</summary>
    public Func<CommandContext, string>? MenuTitle { get; init; }
    /// <summary>The menu line is not shown at all (Open Here in the 5th app while there are four); null = always shown.</summary>
    public Func<CommandContext, bool>? MenuHidden { get; init; }

    public bool IsEnabled(CommandContext context)
    {
        if (!context.Pane.ListsFolder && TerminalRules.TargetOf(Id) == TerminalCommandTarget.None) return false;
        return When?.Invoke(Shown(Id, context, make: false)) ?? true;
    }
}
