import Foundation

/// The small hook in the user's shell (TM2, after Hap's E19.2) that says when it is waiting for a command, so the file pane can
/// move the shell there without ever typing into something else. It is put in WITHOUT touching the user's dotfiles:
///
/// - **zsh** starts with `ZDOTDIR` at our folder, whose `.zshenv` / `.zprofile` run the user's own first and by the end of
///   `.zprofile` give `ZDOTDIR` back, so `/etc/zshrc` (HISTFILE), `~/.zshrc`, `~/.zlogin` and child shells are the user's. The
///   hooks install themselves before the first prompt, after every startup file. **zsh is never typed into**: the app sends a key
///   of its own followed by the folder, only while the line editor has the terminal, and the editor decides whether its line is
///   empty.
/// - **bash** starts with `--rcfile` at our file, which does what a login shell would and appends to `PROMPT_COMMAND`. It gets
///   ` cd -- '<folder>'` typed, only at a primary prompt with nothing typed since, while its line editor has the terminal
///   (never into a `read`); ⌃U goes first, so what a program's question left on the line is not run with it.
/// - anything else starts as before and is never typed into (the file pane still follows its `cd`).
///
/// The marks are a private OSC code carrying a per-shell secret, so what a program — or a machine behind ssh — prints cannot
/// pass for the shell.
public enum ShellIntegration {
    public enum Kind: Sendable, Equatable { case zsh, bash }

    /// The OSC code of our marks (nobody else's).
    public static let osc = 6973

    public static func kind(of shell: String) -> Kind? {
        switch ShellLaunch.name(of: shell) {
        case "zsh": .zsh
        case "bash": .bash
        default: nil
        }
    }

    // MARK: how the shell is started

    public struct Setup: Equatable, Sendable {
        public var argv: [String]
        public var environment: [String: String]
    }

    /// The arguments and extra environment that give `shell` the hooks from `root` (`write(to:)` filled it); `nil` = none.
    /// `userZDOTDIR` is the user's own, handed back to them by the shim.
    public static func setup(shell: String, root: String, userZDOTDIR: String?, secret: String) -> Setup? {
        switch kind(of: shell) {
        case .zsh:
            var environment = ["ZDOTDIR": root + "/zsh", "SUPEREXPLORER_SECRET": secret]
            if let userZDOTDIR, !userZDOTDIR.isEmpty { environment["SUPEREXPLORER_ZDOTDIR"] = userZDOTDIR }
            return Setup(argv: [ShellLaunch.loginName(of: shell)], environment: environment)
        case .bash:
            return Setup(
                argv: [ShellLaunch.name(of: shell), "--rcfile", root + "/bash/bashrc", "-i"],
                environment: ["SUPEREXPLORER_SECRET": secret, "BASH_SILENCE_DEPRECATION_WARNING": "1"])
        case nil:
            return nil
        }
    }

    /// Make `root` hold exactly the current scripts, in folders only the user can enter, as files only the user can read or write.
    /// Throws when it cannot (the shell then starts without the hooks).
    public static func write(to root: URL) throws {
        let files = FileManager.default
        for (name, content) in scripts {
            let file = root.appendingPathComponent(name)
            let folder = file.deletingLastPathComponent()
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for directory in [root, folder] {
                try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            }
            let current = try? files.attributesOfItem(atPath: file.path)
            if current?[.type] as? FileAttributeType == .typeRegular, current?[.posixPermissions] as? Int == 0o600,
                (try? String(contentsOf: file, encoding: .utf8)) == content
            {
                continue
            }
            // a new file moved over the old one: never half a script, and a link somebody put there is replaced, not followed
            let temporary = folder.appendingPathComponent(".\(UUID().uuidString)")
            guard files.createFile(atPath: temporary.path, contents: Data(content.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            guard rename(temporary.path, file.path) == 0 else {
                try? files.removeItem(at: temporary)
                throw CocoaError(.fileWriteUnknown)
            }
        }
    }

    // MARK: the marks

    public enum Mark: Equatable, Sendable {
        /// A primary prompt is up.
        case prompt
        /// A command line is about to run ("npm run dev").
        case command(String)
        /// The line editor would not take the folder: there is text on the line.
        case refused
    }

    /// The text of one of our OSC sequences (`<secret>;P`, `<secret>;C;<percent-encoded line>`, `<secret>;R`); `nil` for anything
    /// without this shell's secret.
    public static func mark(_ payload: String, secret: String) -> Mark? {
        let parts = payload.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, !secret.isEmpty, parts[0] == secret else { return nil }
        switch parts[1] {
        case "P": return .prompt
        case "R": return .refused
        case "C":
            guard parts.count == 3 else { return nil }
            return .command(parts[2].removingPercentEncoding ?? parts[2])
        default: return nil
        }
    }

    // MARK: asking the shell to change folder

    /// What is sent to move the shell to `folder`; `nil` for a shell that is never typed into, and for a folder whose name holds a
    /// control character (it would press Enter on the way).
    public static func request(folder: String, kind: Kind) -> [UInt8]? {
        guard folder.hasPrefix("/"), !folder.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            return nil
        }
        switch kind {
        // a key only our widget knows, then the folder ended like a paste: read whole, never as keys
        case .zsh: return Array("\u{1B}[5733~\(folder)\u{1B}[201~".utf8)
        case .bash: return Array("\u{15} cd -- \(word(folder))\r".utf8)
        }
    }

    /// `folder` as one shell word that can do no harm whatever the shell is doing when it arrives: a plain ASCII name in 'single
    /// quotes' (a line editor in a C locale would read other bytes as meta keys), anything else as $'\x..' byte by byte — no character of the name reaches the shell as itself, so even inside a quote the
    /// user left open it cannot close it and run what follows.
    static func word(_ folder: String) -> String {
        let plain = folder.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || " /._-+@,:=%".unicodeScalars.contains($0))
        }
        if plain { return "'\(folder)'" }
        return "$'" + folder.utf8.map { String(format: "\\x%02x", $0) }.joined() + "'"
    }

    /// What starts `command` at the prompt (TM12: a saved setup's server or agent; `ShellProgram` says what may). zsh gets a key of our
    /// own, as for a folder, and runs it only at an empty first line.
    public static func run(_ command: String, kind: Kind) -> [UInt8]? {
        guard !command.isEmpty, !command.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        switch kind {
        case .zsh: return Array("\u{1B}[5734~\(command)\u{1B}[201~".utf8)
        case .bash: return Array("\u{15}\(command)\r".utf8)
        }
    }

    // MARK: the scripts

    static let scripts: [String: String] = [
        "zsh/.zshenv": zshenv, "zsh/.zprofile": zprofile, "zsh/hooks.zsh": hooks, "bash/bashrc": bashrc,
    ]

    private static let zshenv = #"""
        # Super Explorer shell integration (zsh): stands in for ~/.zshenv. Every file here runs your own file of the same
        # name first; by the end of .zprofile ZDOTDIR is yours again. Your dotfiles are not touched.
        typeset -g __se_dir=$ZDOTDIR __se_secret=${SUPEREXPLORER_SECRET-} __se_user_zdotdir=${SUPEREXPLORER_ZDOTDIR-}
        unset SUPEREXPLORER_SECRET SUPEREXPLORER_ZDOTDIR
        if [[ -n $__se_user_zdotdir ]]; then ZDOTDIR=$__se_user_zdotdir; else unset ZDOTDIR; fi
        if [[ -r ${ZDOTDIR:-$HOME}/.zshenv ]]; then
          builtin source "${ZDOTDIR:-$HOME}/.zshenv"
        fi
        # your .zshenv may have moved ZDOTDIR itself: your other files are there
        __se_user_zdotdir=${ZDOTDIR-}
        ZDOTDIR=$__se_dir

        """#

    private static let zprofile = #"""
        # Super Explorer shell integration (zsh): stands in for ~/.zprofile, then gives ZDOTDIR back.
        if [[ -n $__se_user_zdotdir ]]; then ZDOTDIR=$__se_user_zdotdir; else unset ZDOTDIR; fi
        if [[ -r ${ZDOTDIR:-$HOME}/.zprofile ]]; then
          builtin source "${ZDOTDIR:-$HOME}/.zprofile"
        fi
        # the hooks go in at the first prompt, after every startup file has run
        if [[ -r $__se_dir/hooks.zsh ]]; then builtin source "$__se_dir/hooks.zsh"; fi
        unset __se_dir __se_user_zdotdir

        """#

    private static let hooks = #"""
        # Super Explorer shell integration (zsh): says when a prompt is up and what runs, and takes "go to this folder".
        #   OSC 6973;<secret>;P          a prompt is up
        #   OSC 6973;<secret>;C;<line>   this command line is about to run (percent-encoded, cut short)
        #   OSC 6973;<secret>;R          the folder was not taken: there is text on the line
        # Super Explorer never types a command into zsh: it sends one key of its own, \e[5733~<folder>\e[201~, and the widget
        # bound to it runs cd only at an empty first line.
        [[ -o interactive ]] || return 0
        [[ -n $__se_secret ]] || return 0

        __se_mark() { printf '\e]6973;%s;%s\a' "$__se_secret" "$1" }

        __se_precmd() { __se_mark P }

        __se_preexec() {
          emulate -L zsh
          local LC_ALL=C
          # not for `exec …`: that shell is replaced by one without these hooks
          local line=${1#"${1%%[![:space:]]*}"} c i out=
          [[ $line != exec(|[[:space:]]*) ]] || return 0
          line=${line[1,200]}
          for (( i = 1; i <= ${#line}; i++ )); do
            c=${line[i]}
            if [[ $c == [-A-Za-z0-9._~/\ ] ]]; then out+=$c
            else out+=%${(l:2::0:)$(( [##16] #c ))}
            fi
          done
          __se_mark "C;$out"
        }

        __se_cd() {
          emulate -L zsh
          local dir=
          zle .bracketed-paste dir 2>/dev/null
          if [[ $CONTEXT == start && -z $BUFFER && -z $PREBUFFER && $dir == /* ]]; then
            BUFFER=" cd -- ${(qq)dir}"
            zle .accept-line
          else
            __se_mark R
          fi
          return 0
        }

        # the same for a program of a saved setup: \e[5734~<command>\e[201~
        __se_run() {
          emulate -L zsh
          local line=
          zle .bracketed-paste line 2>/dev/null
          if [[ $CONTEXT == start && -z $BUFFER && -z $PREBUFFER && -n $line ]]; then
            BUFFER=$line
            zle .accept-line
          fi
          return 0
        }

        # bound again for every line, in every keymap, so a plugin that rebuilt them cannot leave the key to be read as text
        __se_line_init() {
          local km
          for km in main emacs viins vicmd; do
            bindkey -M $km '\e[5733~' __se_cd 2>/dev/null
            bindkey -M $km '\e[5734~' __se_run 2>/dev/null
          done
        }

        # runs once, before the first prompt: your startup files are done, so these hooks come last
        __se_install() {
          emulate -L zsh
          precmd_functions=(${precmd_functions:#__se_install})
          if autoload -Uz add-zle-hook-widget 2>/dev/null; then
            zle -N __se_cd
            zle -N __se_run
            zle -N __se_line_init
            add-zle-hook-widget line-init __se_line_init
            # now too: a plugin that takes zle-line-init over must not leave the key unbound, to land on the line as text
            __se_line_init
            precmd_functions+=(__se_precmd)
            preexec_functions+=(__se_preexec)
            __se_precmd
          fi
        }
        precmd_functions+=(__se_install)

        """#

    private static let bashrc = #"""
        # Super Explorer shell integration (bash): bash ignores --rcfile in a login shell, so this file does what a login
        # shell would, then says at every prompt that it is waiting. Your dotfiles are not touched.
        __se_secret=${SUPEREXPLORER_SECRET-}
        unset SUPEREXPLORER_SECRET
        if [ -r /etc/profile ]; then . /etc/profile; fi
        for __se_file in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
          if [ -r "$__se_file" ]; then . "$__se_file"; break; fi
        done
        unset __se_file
        if [ -n "$__se_secret" ]; then
          __se_prompt() { printf '\033]6973;%s;P\007' "$__se_secret"; }
          if [[ "$(declare -p PROMPT_COMMAND 2>/dev/null)" == "declare -a"* ]]; then
            PROMPT_COMMAND+=('declare -F __se_prompt >/dev/null && __se_prompt')
          else
            # guarded: a profile that exports PROMPT_COMMAND hands it to shells that have no __se_prompt
            PROMPT_COMMAND="${PROMPT_COMMAND:+$PROMPT_COMMAND$'\n'}declare -F __se_prompt >/dev/null && __se_prompt"
          fi
        fi

        """#
}
