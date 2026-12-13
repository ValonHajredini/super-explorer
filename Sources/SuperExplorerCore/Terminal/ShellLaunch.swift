import Foundation

/// How a terminal's shell is started (TM1): which program, under which name, with which environment.
public enum ShellLaunch {
    /// macOS's own default since Catalina.
    public static let fallback = "/bin/zsh"

    /// The user's shell: `$SHELL` when it is an absolute path to an executable, else zsh.
    public static func shell(
        environment: [String: String], isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String {
        guard let shell = environment["SHELL"], shell.hasPrefix("/"), isExecutable(shell) else { return fallback }
        return shell
    }

    /// The shell's file name: "/bin/zsh" → "zsh".
    public static func name(of shell: String) -> String { String(shell.split(separator: "/").last ?? "zsh") }

    /// `argv[0]` with a leading dash makes it a login shell, the way Terminal.app starts one: the user's profile runs.
    public static func loginName(of shell: String) -> String { "-" + name(of: shell) }

    /// The app's environment, minus what belongs to the app or to the terminal it may have been started from, plus what a
    /// program in a terminal expects. `isolated` (tests) also drops whatever would send the shell to the developer's own
    /// startup files or history.
    public static func environment(
        base: [String: String], shell: String, folder: String, home: String, version: String, isolated: Bool
    ) -> [String: String] {
        var env = base.filter { key, _ in
            !key.hasPrefix("SE_") && !key.hasPrefix("TERM_") && !["COLUMNS", "LINES", "OLDPWD", "TERMCAP"].contains(key)
        }
        if isolated {
            for key in ["ZDOTDIR", "HISTFILE", "BASH_ENV", "ENV", "PROMPT", "PS1", "RPROMPT"] { env[key] = nil }
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "SuperExplorer"
        env["TERM_PROGRAM_VERSION"] = version
        env["SHELL"] = shell
        env["HOME"] = home
        // the shell is started IN the folder, not by a `cd`: without PWD it names it by its real path (/private/tmp for /tmp)
        env["PWD"] = folder
        // an app started from the Dock has no locale: without one the shell cannot show or type non-ASCII
        if env["LANG"] == nil, env["LC_ALL"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env
    }
}

/// The terminal pane's title: "zsh — ~/Projects/app".
public enum TerminalTitle {
    public static func displayPath(_ folder: String, home: String) -> String {
        if folder == home { return "~" }
        if folder.hasPrefix(home + "/") { return "~" + folder.dropFirst(home.count) }
        return folder
    }

    public static func make(shell: String, folder: String, home: String) -> String {
        "\(shell) — \(displayPath(folder, home: home))"
    }
}
