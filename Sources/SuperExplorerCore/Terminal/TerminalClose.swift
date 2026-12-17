import Foundation

// Closing a terminal that is running something asks first (TM2, Hap's E19.4): which panes a change would end, and the words.

extension TabState {
    /// The terminals a change to `layout` would end: those among the panes a smaller layout lets go (`keptPanes`).
    public func terminalsEnded(by layout: TabLayout) -> [PaneID] {
        guard panes.count > layout.paneCount else { return [] }
        let kept = Set(Self.keptPanes(panes.map(\.id), active: activePaneID, target: layout.paneCount))
        return terminalPanes.map(\.id).filter { !kept.contains($0) }
    }

    /// Every shell of these panes (the terminal ones among them), in reading order — what closing the panes ends (TM3): a pane that was
    /// split has several, and the question asks about all of them.
    public func shells(ofPanes ids: [PaneID]) -> [TerminalShellID] {
        ids.flatMap { id in panes.first { $0.id == id && !$0.listsFolder }?.shells ?? [] }
    }

    /// The shells a change to `layout` would end.
    public func shellsEnded(by layout: TabLayout) -> [TerminalShellID] { shells(ofPanes: terminalsEnded(by: layout)) }
}

/// A terminal with something running in it: what, and where.
public struct BusyTerminal: Equatable, Sendable {
    public var command: String
    public var folder: String

    public init(command: String, folder: String) {
        self.command = command
        self.folder = folder
    }
}

public enum CloseTerminalQuestion {
    static let commandLimit = 80

    /// "npm run dev" — one line, cut with "…" when it is long.
    public static func shortened(_ command: String) -> String {
        let line = command.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return line.count > commandLimit ? String(line.prefix(commandLimit - 1)) + "…" : line
    }

    public static func title(_ busy: [BusyTerminal]) -> String {
        busy.count > 1 ? String(localized: "Close the terminals?") : String(localized: "Close the terminal?")
    }

    public static func message(_ busy: [BusyTerminal]) -> String {
        if busy.count == 1 {
            return String(localized: "“\(shortened(busy[0].command))” is still running in \(busy[0].folder).")
        }
        let lines = busy.map { String(localized: "“\(shortened($0.command))” in \($0.folder)") }
        return ([String(localized: "\(busy.count) terminals are still running commands."), ""] + lines).joined(separator: "\n")
    }
}

/// The arguments of a process as the system hands them over (`sysctl` KERN_PROCARGS2): the count, the program's path, padding,
/// then the arguments, each ended by a zero byte (the environment follows and is not read).
public enum ProcessArguments {
    public static func parse(_ data: [UInt8]) -> [String] {
        guard data.count > 4 else { return [] }
        let count = data[0..<4].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        var at = 4
        while at < data.count, data[at] != 0 { at += 1 }  // the program's path
        while at < data.count, data[at] == 0 { at += 1 }
        var arguments: [String] = []
        while arguments.count < count, at < data.count {
            let end = data[at...].firstIndex(of: 0) ?? data.count
            arguments.append(String(decoding: data[at..<end], as: UTF8.self))
            at = end + 1
        }
        return arguments
    }

    /// "npm run dev": the program by its name, then what it was given.
    public static func commandLine(_ arguments: [String]) -> String? {
        guard let first = arguments.first, !first.isEmpty else { return nil }
        let name = (first as NSString).lastPathComponent
        return ([name] + arguments.dropFirst()).joined(separator: " ")
    }
}
