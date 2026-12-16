using System.Text;

namespace SuperExplorer.Core;

/// <summary>How a shell is started: the command line, the folder, and what is added to the environment.</summary>
public sealed record ShellStart(string CommandLine, string WorkingDirectory, IReadOnlyDictionary<string, string> Environment);

/// <summary>What the machine offers; the app fills it in.</summary>
public sealed record ShellPrograms(string PowerShell, string Cmd, string Wsl, string BashRcFile)
{
    /// <summary>Tests only: the user's profile scripts are not run, and nothing is added to the shell's history.</summary>
    public bool NoProfile { get; init; }
    /// <summary>Tests only: a script run in the profile's place.</summary>
    public string? Profile { get; init; }
}

/// <summary>
/// The command lines, with the small hook that says when the shell is waiting for a command and where it is, so "follow folder"
/// never types into anything else. The hook is put in without touching the user's files. Its marks are a private OSC code
/// carrying a per-shell secret, so what a program prints cannot pass for the shell.
/// </summary>
public static class ShellLaunch
{
    public const int Osc = 6973;

    public static ShellStart Start(TerminalSettings settings, ShellPrograms programs, string folder, string fallbackFolder, string secret, string? userPrompt = null)
    {
        var environment = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["TERM_PROGRAM"] = "SuperExplorer",
            ["COLORTERM"] = "truecolor",
        };
        switch (settings.Shell)
        {
            case ShellKind.Cmd:
                environment["PROMPT"] = $"$E]{Osc};{secret};D;$P$E\\" + (string.IsNullOrEmpty(userPrompt) ? "$P$G" : userPrompt);
                var start = folder.StartsWith(@"\\", StringComparison.Ordinal) ? fallbackFolder : folder;
                return new ShellStart($"\"{programs.Cmd}\"" + (programs.NoProfile ? " /D" : ""), start, environment);
            case ShellKind.Wsl:
                environment["SUPEREXPLORER_SECRET"] = secret;
                environment["WSLENV"] = "SUPEREXPLORER_SECRET/u";
                var line = new StringBuilder($"\"{programs.Wsl}\"");
                if (!string.IsNullOrEmpty(settings.Distro)) line.Append(" -d ").Append(Argument(settings.Distro));
                line.Append(" --cd ").Append(Argument(folder));
                line.Append(" -- bash --rcfile ").Append(Argument(TerminalText.ToWslPath(programs.BashRcFile))).Append(" -i");
                return new ShellStart(line.ToString(), fallbackFolder, environment);
            default:
                var encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(PowerShellHook(secret, programs)));
                var profile = programs.NoProfile ? " -NoProfile" : "";
                return new ShellStart($"\"{programs.PowerShell}\" -NoLogo{profile} -NoExit -EncodedCommand {encoded}", folder, environment);
        }
    }

    /// <summary>One argument of a Windows command line.</summary>
    public static string Argument(string value)
    {
        // wsl.exe takes the quotes of an argument that needs none literally ("-d "Ubuntu"" is "no such distribution")
        if (value.Length > 0 && value.IndexOfAny([' ', '\t', '"']) < 0 && !value.EndsWith('\\')) return value;
        var made = new StringBuilder("\"");
        var backslashes = 0;
        foreach (var c in value)
        {
            if (c == '"') made.Append('\\', backslashes + 1);
            backslashes = c == '\\' ? backslashes + 1 : 0;
            made.Append(c);
        }
        return made.Append('\\', backslashes).Append('"').ToString();
    }

    private static string PowerShellHook(string secret, ShellPrograms programs)
    {
        var script = new StringBuilder();
        if (programs.NoProfile) script.Append("try { Set-PSReadLineOption -HistorySaveStyle SaveNothing } catch {}\n");
        if (programs.Profile != null)
            script.Append(". ([scriptblock]::Create((Get-Content -Raw -LiteralPath ").Append(TerminalText.Quote(ShellKind.PowerShell, programs.Profile)).Append(")))\n");
        script.Append(
            $$"""
            $global:__sePrompt = $function:prompt
            function global:prompt {
              $at = $executionContext.SessionState.Path.CurrentLocation
              $folder = if ($at.Provider.Name -eq 'FileSystem') { $at.ProviderPath } else { '' }
              $bytes = [Text.Encoding]::UTF8.GetBytes($folder)
              [Console]::Write("$([char]27)]{{Osc}};{{secret}};P;$([Convert]::ToBase64String($bytes))$([char]7)")
              & $global:__sePrompt
            }
            """);
        return script.ToString();
    }

    /// <summary>bash in WSL: what a login shell would read, then a mark at every prompt.</summary>
    public static readonly string BashRc = string.Join('\n',
        "# Super Explorer: what a login shell would read, then a mark at every prompt. Your files are not touched.",
        "__se_secret=${SUPEREXPLORER_SECRET-}",
        "unset SUPEREXPLORER_SECRET",
        "if [ -r /etc/profile ]; then . /etc/profile; fi",
        "for __se_file in \"$HOME/.bash_profile\" \"$HOME/.bash_login\" \"$HOME/.profile\"; do",
        "  if [ -r \"$__se_file\" ]; then . \"$__se_file\"; break; fi",
        "done",
        "unset __se_file",
        "if [ -n \"$__se_secret\" ]; then",
        "  __se_prompt() { printf '\\033]6973;%s;P;%s\\007' \"$__se_secret\" \"$(printf '%s' \"$PWD\" | base64 | tr -d '\\n')\"; }",
        "  PROMPT_COMMAND=\"__se_prompt${PROMPT_COMMAND:+;$PROMPT_COMMAND}\"",
        "fi", "");

    /// <summary>
    /// The folder a mark of this shell carries ("" = the shell is somewhere that is no folder); null for anything without this
    /// shell's secret, or that is not a mark.
    /// </summary>
    public static string? PromptFolder(string payload, string secret, ShellKind kind, string? distro)
    {
        var parts = payload.Split(';', 3);
        if (parts.Length != 3 || secret.Length == 0 || parts[0] != secret) return null;
        if (parts[1] == "D") return parts[2];
        if (parts[1] != "P") return null;
        try
        {
            var folder = new UTF8Encoding(false, true).GetString(Convert.FromBase64String(parts[2]));
            return kind == ShellKind.Wsl ? TerminalText.FromWslPath(folder, distro) ?? "" : folder;
        }
        catch (Exception e) when (e is FormatException or ArgumentException) { return null; }
    }
}
