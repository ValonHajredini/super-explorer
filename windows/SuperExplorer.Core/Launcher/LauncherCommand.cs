namespace SuperExplorer.Core;

/// <summary>What to start, with what arguments, in which folder. No shell text is ever built: the program and each argument are separate.</summary>
public sealed record LaunchPlan(string Program, IReadOnlyList<string> Arguments, string WorkingDirectory, bool OwnConsole = false);

/// <summary>
/// "Open here" starts an app or a custom command ("+ Add command…": <c>npm run dev</c>) on a folder. The folder's name is NEVER part
/// of any shell text — a Windows name can hold <c>&amp; ^ % $ ' ; ( ) , #</c> and spaces. It is the new process's working directory, and
/// an app that wants it as an argument gets it as ONE argument of the argument list (never pasted into a command line); the
/// user's own one-line command goes to the shell as ONE argument as well. Nothing is started through <c>cmd /c</c>.
/// </summary>
public static class LauncherCommand
{
    public const int MaxLength = 2000;

    public enum Problem { Empty, TooLong, NotOneLine }

    public static string Message(Problem problem) => problem switch
    {
        Problem.Empty => "There is no command to run.",
        Problem.TooLong => "That command is too long.",
        _ => "A command must be a single line.",
    };

    /// <summary>Why a command cannot be saved or run, or null when it is fine.</summary>
    public static Problem? ProblemWith(string command)
    {
        if (string.IsNullOrWhiteSpace(command)) return Problem.Empty;
        if (command.Length > MaxLength) return Problem.TooLong;
        // a line break would be a second command, a control character a keystroke
        if (command.Any(c => (c < 0x20 && c != '\t') || c == 0x7F)) return Problem.NotOneLine;
        return null;
    }

    /// <summary>The app on the folder, the way its kind wants (<see cref="LauncherStyle"/>).</summary>
    public static LaunchPlan ForApp(string program, LauncherStyle style, string folder) =>
        new(program, style == LauncherStyle.FolderArgument ? [folder] : IsWindowsTerminal(program) ? ["-d", "."] : [], folder);

    // Windows Terminal starts in its profile's startingDirectory (%USERPROFILE% by default), not where it was started from;
    // "-d ." names the working directory without putting the folder's name (and any ';' in it) on the command line.
    private static bool IsWindowsTerminal(string program)
    {
        var file = System.IO.Path.GetFileName(program);
        return file.Equals("wt.exe", StringComparison.OrdinalIgnoreCase) || file.Equals("WindowsTerminal.exe", StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>
    /// The user's command in a PowerShell that stays open, started in the folder. <paramref name="shell"/> is <c>pwsh.exe</c> or
    /// <c>powershell.exe</c>; the command is one argument of <c>-Command</c>.
    /// </summary>
    public static LaunchPlan ForCommand(string shell, string command, string folder, bool keepOpen = true)
    {
        var arguments = new List<string> { "-NoLogo" };
        if (keepOpen) arguments.Add("-NoExit");
        arguments.Add("-Command");
        arguments.Add(command.Trim().Replace('\t', ' '));
        return new LaunchPlan(shell, arguments, folder, OwnConsole: true);
    }
}
