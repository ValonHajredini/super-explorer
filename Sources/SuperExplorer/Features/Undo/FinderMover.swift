import Foundation
import SuperExplorerCore

/// The last resort of a put-back (P4): ask Finder to move the item out of the Trash, for when macOS keeps the Trash from the app
/// (no Full Disk Access). Finder may read and write the Trash whatever the app's own privacy rights are; the first time, macOS asks
/// once "Super Explorer wants to control Finder" (Automation — `NSAppleEventsUsageDescription`). Never used under e2e.
///
/// The paths travel as `argv` of the script, never as part of its text. Finder never replaces anything: without `replacing`, it
/// refuses an occupied name (`UndoEngine` checks the place first and checks afterwards that the item that arrived is the right one).
nonisolated enum FinderMover {
    /// `Application('Finder').move(Path(src), {to: Path(destDir)})`; prints `{url}`, the moved item's `file://` URL as Finder reports it.
    static let script = """
        function run(argv) {
          const Finder = Application('Finder')
          const moved = Finder.move(Path(argv[0]), { to: Path(argv[1]) })
          let url = null
          try { url = moved.url() } catch (e) { url = null }
          return JSON.stringify({ url: typeof url === 'string' ? url : null })
        }
        """

    /// Have Finder move `source` into the folder `destination`, under the name it has. Answers where the item landed when Finder says
    /// (`nil` otherwise — the caller then expects it at `destination/<name of source>`). Throws `FinderMoveError`.
    static func move(_ source: URL, to destination: URL, timeout: TimeInterval = 60) throws -> URL? {
        let output = try run(script: script, arguments: [source.path, destination.path], timeout: timeout)
        struct Reply: Decodable { var url: String? }
        guard let data = output.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
            let reply = try? JSONDecoder().decode(Reply.self, from: data), let text = reply.url,
            let url = URL(string: text), url.isFileURL
        else { return nil }
        return PathUtil.url(url.path)
    }

    /// What osascript's stderr says about a failed Finder call.
    static func classify(_ text: String) -> FinderMoveError {
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if has("-1743\\b|not authori[sz]ed") { return .denied }
        if has("-15267\\b|-48\\b|already exists") { return .nameTaken }
        if has("-10010\\b|-1728\\b|-43\\b|-35\\b|can.t get|doesn.t exist") { return .noSuchItem }
        return .other(text)
    }

    private static func run(script: String, arguments: [String], timeout: TimeInterval) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script, "--"] + arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { throw FinderMoveError.other(error.localizedDescription) }
        let pid = process.processIdentifier
        // an osascript that hangs (in an Apple Event, say) must not outlive its timeout: kill THIS process, nobody else's
        let killer = DispatchWorkItem { kill(pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationStatus == 0 else {
            throw classify(String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return String(decoding: stdout, as: UTF8.self)
    }
}
