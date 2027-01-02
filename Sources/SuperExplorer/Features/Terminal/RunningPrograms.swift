import Darwin
import Foundation
import SuperExplorerCore

/// Which programs the terminals run that a saved setup may start again (TM12), and how. What may be remembered at all is Core's
/// `ShellProgram`; this asks the system and reads the agents' own records — never what was said in a conversation.
enum RunningPrograms {
    /// Which conversation each shell's agent is in: two Codex in one folder must not both claim the same one.
    private static var claimed: [TerminalShellID: String] = [:]

    private static var home: URL { AppServices.shared.environment.home }

    static func program(group: pid_t, line: String?, folder: String?, shell: TerminalShellID) -> ShellProgram? {
        for pid in [group] + ShellProcess.members(ofGroup: group).filter({ $0 != group }) {
            guard case .agent(let agent, let said, let options)? = ShellProgram.agent(arguments: ProcessArguments.parse(ShellProcess.arguments(of: pid)))
            else { continue }
            let conversation: String?
            switch agent {
            case .claude: conversation = claudeSession(of: pid) ?? said
            case .codex:
                let others = Set(claimed.filter { $0.key != shell && TerminalSession.all[$0.key] != nil }.values)
                conversation = said ?? folder.flatMap { codexConversation(since: startTime(of: pid), folder: $0, except: others) }
            }
            claimed[shell] = conversation
            return .agent(agent, conversation: conversation, options: options)
        }
        return line.flatMap(ShellProgram.server(line:))
    }

    /// The conversation is still open in another process (two Claudes in one would tear it apart).
    static func isStillOpen(_ program: ShellProgram) -> Bool {
        guard case .agent(.claude, let conversation?, _) = program else { return false }
        return isOpenElsewhere(conversation)
    }

    /// The line to type.
    static func line(toStart program: ShellProgram) -> String {
        guard case .agent(let agent, let conversation?, _) = program else { return program.commandLine() }
        switch agent {
        case .claude:
            // one in which nothing was said yet has no record, and `--resume` would only fail
            return program.commandLine(resumes: hasClaudeRecord(conversation))
        case .codex: return program.commandLine()
        }
    }

    // MARK: Claude Code — `~/.claude/sessions/<pid>.json` says which conversation a running one is in

    private struct ClaudeSession: Decodable { var pid: Int32; var sessionId: String }

    private static func claudeSession(at file: URL) -> ClaudeSession? {
        guard let data = try? Data(contentsOf: file), let session = try? JSONDecoder().decode(ClaudeSession.self, from: data),
            ShellProgram.isConversation(session.sessionId)
        else { return nil }
        return session
    }

    private static var claudeSessions: URL { home.appendingPathComponent(".claude/sessions", isDirectory: true) }

    private static func claudeSession(of pid: pid_t) -> String? {
        claudeSession(at: claudeSessions.appendingPathComponent("\(pid).json"))?.sessionId
    }

    private static func isOpenElsewhere(_ conversation: String) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: claudeSessions, includingPropertiesForKeys: nil)) ?? []
        return files.contains { file in
            guard file.pathExtension == "json", let session = claudeSession(at: file), session.sessionId == conversation else { return false }
            // the file of one that crashed stays behind, and its number may be another program's by now
            guard case .agent(.claude, _, _)? = ShellProgram.agent(arguments: ProcessArguments.parse(ShellProcess.arguments(of: session.pid)))
            else { return false }
            return true
        }
    }

    private static func hasClaudeRecord(_ conversation: String) -> Bool {
        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true).path
        return ((try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []).contains {
            FileManager.default.fileExists(atPath: "\(projects)/\($0)/\(conversation).jsonl")
        }
    }

    // MARK: Codex — no process says it: the record last written to since it started, held in its folder

    private static func startTime(of pid: pid_t) -> Date {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return .now }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
    }

    private static func codexConversation(since start: Date, folder: String, except others: Set<String>) -> String? {
        let files = FileManager.default
        func children(_ folder: URL) -> [URL] {
            ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
        }
        // <year>/<month>/<day>: the last weeks are enough, an older one that is gone on with is rare
        let days = children(home.appendingPathComponent(".codex/sessions", isDirectory: true)).prefix(2)
            .flatMap(children).prefix(2).flatMap(children)
        let recent = days.flatMap(children).compactMap { file -> (URL, Date)? in
            guard file.pathExtension == "jsonl",
                let written = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, written >= start
            else { return nil }
            return (file, written)
        }
        for (file, _) in recent.sorted(by: { $0.1 > $1.1 }).prefix(50) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            // the first line carries the instructions too: some tens of kilobytes
            let head = (try? handle.read(upToCount: 1 << 20)) ?? Data()
            if let id = CodexRecord.conversation(firstLine: head.prefix { $0 != 10 }, folder: folder), !others.contains(id) { return id }
        }
        return nil
    }

    // MARK: a whole tab

    /// `saved`, the snapshot of `tab`, with what its shells run now (a shell that was not on screen yet: what it is still to start).
    /// A tab that is no saved setup brings back its agents only (TM13): a conversation is the user's work, a server is the setup's.
    static func fill(_ saved: SessionTab, from tab: TabState) -> SessionTab {
        var saved = saved
        for (at, pane) in tab.panes.enumerated() where pane.isTerminal && saved.panes.indices.contains(at) {
            let programs = pane.shells.map { shell -> ShellProgram? in
                let program = if let session = TerminalSession.all[shell] { session.program } else { pane.programs[shell.raw] }
                return tab.setupID != nil || program?.isAgent == true ? program : nil
            }
            saved.panes[at].programs = programs.contains { $0 != nil } ? programs : nil
        }
        return saved
    }
}
