using System.Text.RegularExpressions;

namespace SuperExplorer.Core;

/// <summary>
/// What is known about one shell from the outside: whether it waits at a prompt, whether its line is empty, and so whether it is
/// busy and whether anything may be typed into it.
/// </summary>
public sealed partial class TerminalStatus
{
    private bool typedAhead;

    /// <summary>The shell has said where it is at least once.</summary>
    public bool MarksSeen { get; private set; }
    public bool AtPrompt { get; private set; }
    public bool LineClean { get; private set; }
    public bool UserActed { get; private set; }

    /// <summary>"cd" may be typed: at a prompt, with nothing on the line.</summary>
    public bool CanType => MarksSeen && AtPrompt && LineClean;

    /// <summary>
    /// Would ending the shell lose something? With marks: a command line was entered and no prompt has come back (a background job
    /// at a prompt does not count). Without them (no hook): the shell has processes of its own.
    /// </summary>
    public bool IsBusy(int childProcesses) => MarksSeen ? !AtPrompt : childProcesses > 0;

    /// <summary>Something went to the shell: keys, a paste, a drop.</summary>
    public void Input(string data, bool byUser = true)
    {
        if (data.Length == 0 || IsReport(data)) return;
        UserActed |= byUser;
        var enter = data.LastIndexOf('\r');
        if (!AtPrompt) typedAhead = true;
        if (enter >= 0)
        {
            AtPrompt = false;
            typedAhead = enter < data.Length - 1;
        }
        LineClean = false;
    }

    public void Prompt()
    {
        MarksSeen = true;
        AtPrompt = true;
        LineClean = !typedAhead;
        typedAhead = false;
    }

    /// <summary>What the terminal answers by itself (cursor position, colours, focus, the mouse): nobody typed it.</summary>
    public static bool IsReport(string data) => Report().IsMatch(data);

    [GeneratedRegex(@"^(\x1b\[\??\d*(;\d+)*R|\x1b\[[?>=]?[\d;]*c|\x1b\[[IO]|\x1b\[\??[\d;]*\$y|\x1b\[\d*n|\x1b\[<[\d;]+[Mm]|\x1b\[[\d;]*t|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1bP[^\x1b]*\x1b\\)+$")]
    private static partial Regex Report();
}

/// <summary>What a command does while the active pane is a terminal.</summary>
public enum TerminalCommandTarget
{
    /// <summary>Runs as ever.</summary>
    Same,
    /// <summary>Is about showing files: runs for the file pane beside the terminal.</summary>
    FilePane,
    /// <summary>Acts on a selection or a listing: there is none.</summary>
    None,
}

public static class TerminalRules
{
    private static readonly string[] ShowsFiles = ["go.", "view.", "list.", "search.", "icon-view."];
    private static readonly string[] ActsOnFiles =
        ["file.", "edit.", "tags.", "dropstack.", "groups.", "archive.", "share.", "favorites.", "peek.", "launcher.", "type-select."];

    public static TerminalCommandTarget TargetOf(string commandId)
    {
        if (commandId is "edit.undo" or "edit.redo") return TerminalCommandTarget.Same;
        if (ShowsFiles.Any(p => commandId.StartsWith(p, StringComparison.Ordinal))) return TerminalCommandTarget.FilePane;
        return ActsOnFiles.Any(p => commandId.StartsWith(p, StringComparison.Ordinal)) ? TerminalCommandTarget.None : TerminalCommandTarget.Same;
    }

    /// <summary>
    /// The chords the terminal hands to the app; every other key is the shell's. (AltGr, which Windows reports as Ctrl+Alt, types
    /// characters: the page leaves it alone.)
    /// </summary>
    public static readonly IReadOnlyList<string> AppChords =
    [
        "ctrl+`", "ctrl+tab", "ctrl+shift+tab", "ctrl+alt+1", "ctrl+alt+2", "ctrl+alt+3", "ctrl+alt+4", "ctrl+alt+w",
        "ctrl+alt+left", "ctrl+alt+right", "ctrl+shift+t", "ctrl+shift+w", "ctrl+shift+n", "ctrl+,",
    ];
}

/// <summary>A terminal about to be closed while it runs something.</summary>
public sealed record BusyTerminal(string Command, string Folder);

/// <summary>What the question says before busy terminals are ended.</summary>
public sealed record CloseTerminalQuestion(string Title, string Message)
{
    public static string Shortened(string command)
    {
        var one = string.Join(' ', command.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        return one.Length <= 80 ? one : one[..80] + "…";
    }

    public static CloseTerminalQuestion For(IReadOnlyList<BusyTerminal> busy)
    {
        static string What(BusyTerminal t) => Shortened(t.Command) is { Length: > 0 } command ? $"“{command}”" : "A command";
        var message = busy.Count == 1
            ? $"{What(busy[0])} is still running in {PathUtil.Name(busy[0].Folder)}."
            : $"{busy.Count} terminals are still running commands.\n\n"
                + string.Join('\n', busy.Select(t => $"{What(t)} in {PathUtil.Name(t.Folder)}"));
        return new(busy.Count == 1 ? "Close the terminal?" : "Close the terminals?", message);
    }
}
