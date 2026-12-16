using SuperExplorer.App.Model;
using SuperExplorer.Core;

namespace SuperExplorer.App.Extensibility;

/// <summary>Which right-click menu a line belongs to: the one of items, or the one of the folder's empty space.</summary>
public enum MenuTarget { Items, Background }

/// <summary>
/// One of the app's own lines in the right-click menu. It sits in the block <paramref name="Group"/>
/// (<see cref="Core.ContextMenuGroup"/>), at <paramref name="Order"/> within it; Windows' lines come after all of them. It runs
/// <see cref="Command"/>, and is there only while that command is registered and enabled.
/// </summary>
public sealed record ContextMenuContribution(string Id, int Order, int Group, MenuTarget Target) : IContribution
{
    public string? Command { get; init; }
    /// <summary>Null = the command's title.</summary>
    public string? Title { get; init; }
    /// <summary>A submenu: these commands, in this order.</summary>
    public Func<CommandContext, IEnumerable<string>>? Submenu { get; init; }
    public Func<CommandContext, bool>? When { get; init; }
    /// <summary>Greyed rather than gone while the command can't run (Paste).</summary>
    public bool KeepDisabled { get; init; }
    /// <summary>Only when Windows' part, which has the same line, is not there.</summary>
    public bool OnlyWithoutShell { get; init; }
    public bool IsDefault { get; init; }
}
