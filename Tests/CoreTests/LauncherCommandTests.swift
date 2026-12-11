import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Launcher commands (LB1): the folder is never shell text")
struct LauncherCommandTests {
    @Test func aCommandMustBeOneNonEmptyLine() {
        #expect(LauncherCommand.problem(with: "npm run dev") == nil)
        #expect(LauncherCommand.problem(with: "  make -j4\t&& ./run ") == nil)
        #expect(LauncherCommand.problem(with: "") == .empty)
        #expect(LauncherCommand.problem(with: " \t ") == .empty)
        #expect(LauncherCommand.problem(with: "echo a\necho b") == .notOneLine)
        #expect(LauncherCommand.problem(with: "echo a\r") == .notOneLine)
        #expect(LauncherCommand.problem(with: "echo \u{1B}[2J") == .notOneLine)
        #expect(LauncherCommand.problem(with: "echo \u{7F}") == .notOneLine)
        #expect(LauncherCommand.problem(with: String(repeating: "a", count: 2001)) == .tooLong)
        #expect(LauncherCommand.problem(with: String(repeating: "a", count: 2000)) == nil)
    }

    @Test func theScriptNeverHoldsTheFolderAndRunsTheUsersLineAsTheyWroteIt() {
        let script = LauncherCommand.script(for: "  npm run dev -- --port 3000  ")
        #expect(script.hasPrefix("#!/bin/zsh -il\n"))
        #expect(script.contains("\nnpm run dev -- --port 3000\n"))
        // the folder arrives as data from the sidecar file, and the script and sidecar remove themselves
        #expect(script.contains(#"read -r -d '' __se_dir < "$0.folder""#) && script.contains(#"rm -f -- "$0" "$0.folder""#))
        #expect(script.contains(#"cd -- "$__se_dir""#))
        // it ends in an interactive shell of the user's, in that folder
        #expect(script.hasSuffix("exec \"${SHELL:-/bin/zsh}\" -il\n"))
    }

    @Test func theSidecarIsTheFoldersBytesAndANul() {
        #expect(LauncherCommand.folderData(for: "/Users/f/Café") == Data("/Users/f/Café".utf8) + Data([0]))
    }

    @Test func theScriptsNameIsReadableAndSafe() {
        #expect(LauncherCommand.scriptName(label: "Dev server") == "Dev server.command")
        #expect(LauncherCommand.scriptName(label: "../../etc/passwd") == "etcpasswd.command")
        #expect(LauncherCommand.scriptName(label: "") == "Launcher command.command")
        #expect(LauncherCommand.scriptName(label: "npm run dev && rm -rf ~") == "npm run dev  rm -rf.command")
        #expect(LauncherCommand.scriptName(label: String(repeating: "x", count: 100)).count == 40 + ".command".count)
        #expect(!LauncherCommand.scriptName(label: "a/b\u{0}c").contains("/"))
    }

    // MARK: the real thing — run the script in a real zsh, in folders with hostile names

    /// Runs `script` the way Terminal would (minus the user's rc files and the final interactive shell) and returns its exit status.
    private func run(script: String, folder: String, in scratch: URL) throws -> (status: Int32, stderr: String) {
        let file = scratch.appendingPathComponent("run.command")
        try Data(script.utf8).write(to: file)
        try Data(LauncherCommand.folderData(for: folder)).write(to: URL(fileURLWithPath: file.path + ".folder"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", file.path]
        // the script ends in `exec $SHELL -il`: here that is a program that just exits, so the test does not sit in a shell
        process.environment = ["SHELL": "/usr/bin/true", "PATH": "/usr/bin:/bin"]
        process.currentDirectoryURL = scratch  // NOT the folder: the script has to get there by itself
        let err = Pipe()
        process.standardError = err
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let text = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, text)
    }

    private func scratchFolder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-LB1-cmd-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test(arguments: [
        "plain", "with space", "it's a \"quote\"", "$(touch pwned) `touch pwned` ${HOME}", "back\\slash \\n", "semi; amp & pipe | star * q ?",
        "new\nline", "tab\there", "-dash-first", "ünïcödé 日本語", " leading and trailing ", "ends with newline\n",
    ])
    func theCommandRunsInTheFolderWhateverItsNameHolds(name: String) throws {
        let scratch = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let folder = scratch.appendingPathComponent("w", isDirectory: true).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let result = try run(script: LauncherCommand.script(for: "pwd -P > result.txt && echo ran >> result.txt"), folder: folder.path, in: scratch)
        #expect(result.status == 0, "\(result.stderr)")

        let written = try String(contentsOf: folder.appendingPathComponent("result.txt"), encoding: .utf8)
        #expect(written == folder.realPath + "\nran\n")
        // nothing in the name ran as a command
        #expect(!FileManager.default.fileExists(atPath: scratch.appendingPathComponent("pwned").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("pwned").path))
        // and the script and its sidecar removed themselves
        #expect(!FileManager.default.fileExists(atPath: scratch.appendingPathComponent("run.command").path))
        #expect(!FileManager.default.fileExists(atPath: scratch.appendingPathComponent("run.command.folder").path))
    }

    @Test func aFolderThatIsGoneRunsNothing() throws {
        let scratch = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let gone = scratch.appendingPathComponent("gone").path
        let result = try run(script: LauncherCommand.script(for: "touch ran-anyway"), folder: gone, in: scratch)
        #expect(result.stderr.contains("not there any more"))
        #expect(!FileManager.default.fileExists(atPath: scratch.appendingPathComponent("ran-anyway").path))
        #expect(!FileManager.default.fileExists(atPath: scratch.appendingPathComponent("gone/ran-anyway").path))
    }

    @Test func theUsersCommandIsTheirOwnShellText() throws {
        // `&&`, a pipe, a variable and a glob mean what they mean in a shell — the command is not escaped or wrapped
        let scratch = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: scratch) }
        try Data().write(to: scratch.appendingPathComponent("a.txt"))
        let result = try run(script: LauncherCommand.script(for: "X=hi && echo $X *.txt | tr a-z A-Z > out.txt"), folder: scratch.path, in: scratch)
        #expect(result.status == 0, "\(result.stderr)")
        #expect(try String(contentsOf: scratch.appendingPathComponent("out.txt"), encoding: .utf8) == "HI A.TXT\n")
    }
}
