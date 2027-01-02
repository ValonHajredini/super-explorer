import Foundation

/// What a shell of a saved setup was running and may be started again (TM12): a dev server (`ng s`), or Claude Code / Codex in the
/// conversation it was in. **Only what is safe to start twice is ever remembered**: a deploy, a migration or an `rm` that happened to run
/// when the app was quit is not. Pure rules; they are asked again when a file is read, so a hand-edited file cannot name anything else.
public enum ShellProgram: Equatable, Hashable, Sendable {
    /// The command line as the user typed it.
    case server(String)
    /// An agent, the conversation it was in (`nil`: none that can be named) and the options it was started with that may be repeated.
    case agent(Agent, conversation: String?, options: [String])

    public enum Agent: String, Codable, Sendable, CaseIterable { case claude, codex }

    public var isAgent: Bool { if case .agent = self { true } else { false } }

    /// The line that starts it. `resumes: false` starts an agent without its conversation (there is nothing recorded to go back to).
    public func commandLine(resumes: Bool = true) -> String {
        switch self {
        case .server(let line): return line
        case .agent(let agent, let conversation, let options):
            var words = [agent.rawValue]
            if resumes, let conversation { words += agent == .claude ? ["--resume", conversation] : ["resume", conversation] }
            return (words + options.map(Self.quoted)).joined(separator: " ")
        }
    }

    /// What the question before opening a setup calls it.
    public var title: String {
        switch self {
        case .server(let line): CloseTerminalQuestion.shortened(line)
        case .agent(.claude, _, _): "Claude Code"
        case .agent(.codex, _, _): "Codex"
        }
    }

    static func quoted(_ word: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:=,@%+")
        if !word.isEmpty, word.unicodeScalars.allSatisfy(plain.contains) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: agents

    /// The agent these arguments started, or `nil`: another program, or a use of it that is no conversation (`claude -p`, `codex exec`,
    /// `claude mcp`). A script's interpreter in front (`node …/bin/codex`) is looked through.
    public static func agent(arguments: [String]) -> ShellProgram? {
        guard let first = arguments.first else { return nil }
        func name(_ path: String) -> String { String(path.split(separator: "/").last ?? "") }
        var rest = arguments.dropFirst()
        var agent = Agent(rawValue: name(first))
        if agent == nil, ["node", "bun", "deno", "sh", "bash", "zsh"].contains(name(first)), let script = rest.first {
            agent = Agent(rawValue: name(script))
            rest = rest.dropFirst()
        }
        guard let agent else { return nil }
        let (switches, values, other) = options(of: agent)
        var conversation: String?
        var kept: [String] = []
        var words = Array(rest)
        if agent == .codex, let verb = words.first, !verb.hasPrefix("-") {
            if verb == "resume" || verb == "fork" { words.removeFirst() } else if other.contains(verb) { return nil }
        } else if agent == .claude, let verb = words.first, other.contains(verb) {
            return nil
        }
        var at = 0
        while at < words.count {
            let word = words[at]
            at += 1
            if word == "--" { break }
            let parts = word.split(separator: "=", maxSplits: 1).map(String.init)
            let next = at < words.count ? words[at] : nil
            if word == "-p" && agent == .claude || word == "--print" { return nil }
            if switches.contains(word) {
                kept.append(word)
            } else if parts.count == 2, values.contains(parts[0]) {
                kept.append(word)
            } else if values.contains(word), let next {
                kept += [word, next]
                at += 1
            } else if parts.count == 2, parts[0] == "--resume", isConversation(parts[1]) {
                conversation = parts[1]
            } else if isConversation(word) {
                conversation = word  // after --resume, -r, --session-id, `codex resume`
            }
            // anything else — a first prompt, an option nobody listed — is not said again
        }
        return .agent(agent, conversation: conversation, options: kept)
    }

    public static func isConversation(_ text: String) -> Bool { UUID(uuidString: text) != nil }

    private static func options(of agent: Agent) -> (switches: Set<String>, values: Set<String>, otherVerbs: Set<String>) {
        switch agent {
        case .claude:
            (
                ["--chrome", "--no-chrome", "--dangerously-skip-permissions", "--ide", "--verbose"],
                ["--model", "--permission-mode", "--add-dir", "--agent", "--settings", "--mcp-config", "--effort", "--plugin-dir"],
                ["mcp", "update", "upgrade", "doctor", "install", "config", "daemon", "plugin", "auth", "setup-token", "agents", "attach", "logs"]
            )
        case .codex:
            (
                ["--dangerously-bypass-approvals-and-sandbox", "--search", "--no-alt-screen", "--no-daemon", "--oss", "--approve-for-me"],
                ["-m", "--model", "-p", "--profile", "-s", "--sandbox", "-a", "--ask-for-approval", "-c", "--config", "--add-dir"],
                ["exec", "e", "login", "logout", "mcp", "review", "apply", "a", "completion", "sandbox", "debug", "app-server", "cloud", "app", "update", "features"]
            )
        }
    }

    // MARK: servers

    /// Tools that only ever serve or watch.
    private static let alwaysServes: Set<String> = [
        "nodemon", "webpack-dev-server", "http-server", "live-server", "browser-sync", "uvicorn",
    ]
    /// Tools by what has to follow them ("" = nothing at all may, as `vite`).
    private static let serves: [String: Set<String>] = [
        "ng": ["s", "serve", "dev"], "vite": ["", "dev", "serve", "preview"], "next": ["dev", "start"], "nuxt": ["dev"], "nuxi": ["dev"],
        "astro": ["dev", "preview"], "nx": ["serve", "dev"], "expo": ["start"], "webpack": ["serve"], "gatsby": ["develop"],
        "storybook": ["dev"], "vue-cli-service": ["serve"], "rails": ["s", "server"], "flask": ["run"], "hugo": ["server", "serve"],
        "jekyll": ["serve"], "ionic": ["serve"], "dotnet": ["watch"], "make": ["dev", "serve", "start", "watch"],
    ]
    private static let packageManagers: Set<String> = ["npm", "pnpm", "yarn", "bun", "turbo"]
    private static let scripts: Set<String> = ["dev", "start", "serve", "watch", "preview", "storybook"]
    private static let changesThings: Set<String> = [
        "install", "i", "ci", "add", "remove", "rm", "uninstall", "update", "upgrade", "publish", "deploy", "release", "link", "version", "exec", "dlx",
    ]

    /// The line to start again when `line` is a dev server, else `nil`. `cd app && ng s` was typed one folder up and the shell is in `app`
    /// by now, so only what follows the `cd` is kept; any other shell syntax is refused.
    public static func server(line: String) -> ShellProgram? {
        let steps = line.components(separatedBy: "&&").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let command = steps.last, steps.dropLast().allSatisfy({ $0.hasPrefix("cd ") && isOneCommand($0) }), isOneCommand(command),
            command.utf8.count < 180  // the shell's hook cuts a line at 200: a longer one may be half of it
        else { return nil }
        var words = command.split(separator: " ").map(String.init)
        while let word = words.first, word.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil { words.removeFirst() }
        if let first = words.first, ["npx", "bunx"].contains(first) { words.removeFirst() }
        guard let first = words.first else { return nil }
        let tool = String(first.split(separator: "/").last ?? "")
        let plain = words.dropFirst().filter { !$0.hasPrefix("-") }
        let verb = plain.first ?? ""
        let isServer: Bool
        if alwaysServes.contains(tool) {
            isServer = true
        } else if let verbs = serves[tool] {
            isServer = verbs.contains(verb)
        } else if packageManagers.contains(tool) {
            let parts = plain.map { Set($0.split(separator: ":").map(String.init)) }
            isServer = parts.contains { !$0.isDisjoint(with: scripts) } && parts.allSatisfy { $0.isDisjoint(with: changesThings) }
        } else if tool == "php" {
            isServer = Array(plain.prefix(2)) == ["artisan", "serve"]
        } else if tool == "python" || tool == "python3" {
            isServer = plain.count >= 2 && plain[0].hasSuffix("manage.py") && plain[1] == "runserver"
        } else if tool == "docker" {
            isServer = Array(plain.prefix(2)) == ["compose", "up"]
        } else {
            isServer = false
        }
        return isServer ? .server(command) : nil
    }

    private static func isOneCommand(_ text: String) -> Bool {
        !text.isEmpty && !text.unicodeScalars.contains { ";|&<>`$(){}#\\!".unicodeScalars.contains($0) || $0.properties.generalCategory == .control }
    }
}

extension ShellProgram: Codable {
    private enum CodingKeys: String, CodingKey { case server, agent, conversation, options }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let line = try c.decodeIfPresent(String.self, forKey: .server) {
            guard let program = Self.server(line: line) else {
                throw DecodingError.dataCorruptedError(forKey: .server, in: c, debugDescription: "not a server")
            }
            self = program
            return
        }
        let agent = try c.decode(Agent.self, forKey: .agent)
        let conversation = try c.decodeIfPresent(String.self, forKey: .conversation).flatMap { Self.isConversation($0) ? $0 : nil }
        let options = (try? c.decodeIfPresent([String].self, forKey: .options)) ?? []
        // through the same door as a running one: only options that may be repeated stay
        guard case .agent(_, _, let allowed)? = Self.agent(arguments: [agent.rawValue] + options) else {
            throw DecodingError.dataCorruptedError(forKey: .options, in: c, debugDescription: "not a conversation")
        }
        self = .agent(agent, conversation: conversation, options: allowed)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .server(let line): try c.encode(line, forKey: .server)
        case .agent(let agent, let conversation, let options):
            try c.encode(agent, forKey: .agent)
            try c.encodeIfPresent(conversation, forKey: .conversation)
            if !options.isEmpty { try c.encode(options, forKey: .options) }
        }
    }
}

// MARK: in a saved tab

extension SessionTab {
    /// What the terminals of the tab start again, in reading order.
    public var programs: [ShellProgram] { panes.flatMap { ($0.programs ?? []).compactMap { $0 } } }

    public func withoutPrograms() -> SessionTab {
        var tab = self
        for at in tab.panes.indices { tab.panes[at].programs = nil }
        return tab
    }
}

extension TerminalSetups {
    /// Remember what the setup's shells run. `running` is the setup's own tab, pane by pane. `forgets: false` (the app looking by itself)
    /// keeps what a shell ran before when nothing runs in it now: a server that was stopped for a moment, or could not start because its
    /// port was taken, is still the setup's. Saving and "Update with This Tab" take the tab as it is.
    @discardableResult
    public mutating func remember(id: String, running: SessionTab, forgets: Bool) -> Bool {
        guard let at = items.firstIndex(where: { $0.id == id }), items[at].tab.panes.count == running.panes.count else { return false }
        let before = items[at]
        for pane in running.panes.indices {
            let now = running.panes[pane].programs ?? []
            let old = forgets ? [] : items[at].tab.panes[pane].programs ?? []
            let merged = (0..<max(now.count, old.count)).map { i in
                (now.indices.contains(i) ? now[i] : nil) ?? (old.indices.contains(i) ? old[i] : nil)
            }
            items[at].tab.panes[pane].programs = merged.contains { $0 != nil } ? merged : nil
        }
        return items[at] != before
    }
}

/// Codex's own record of a conversation: the first line of `~/.codex/sessions/<y>/<m>/<d>/rollout-<time>-<id>.jsonl`.
public enum CodexRecord {
    /// The conversation's id when it is an interactive one held in `folder`.
    public static func conversation(firstLine: Data, folder: String) -> String? {
        struct Line: Decodable {
            struct Payload: Decodable { var id: String?; var cwd: String?; var originator: String? }
            var type: String
            var payload: Payload
        }
        guard let line = try? JSONDecoder().decode(Line.self, from: firstLine), line.type == "session_meta", line.payload.cwd == folder,
            line.payload.originator != "codex_exec", let id = line.payload.id, ShellProgram.isConversation(id)
        else { return nil }
        return id
    }
}
