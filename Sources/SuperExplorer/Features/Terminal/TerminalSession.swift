import AppKit
import SuperExplorerCore
import SwiftTerm

/// One terminal pane's screen and shell. It lives **outside the pane's view controller**, keyed by the pane: a pane that is
/// rebuilt or moved keeps its shell; the shell ends when its pane is closed or stops being a terminal, its tab or window closes,
/// or the app quits.
final class TerminalSession {
    let paneID: PaneID
    let view = TerminalPaneView()
    /// The window's model the pane lives in.
    private(set) weak var model: BrowserModel?
    /// "zsh" — what the pane's title starts with.
    let shellName: String
    private let shell: String
    private var process: ShellProcess?
    private var started = false
    private var startedAt = ContinuousClock.now
    private var folderCheck: Task<Void, Never>?

    /// Every session, by pane.
    private(set) static var all: [PaneID: TerminalSession] = [:]

    static func session(for paneID: PaneID, model: BrowserModel) -> TerminalSession {
        if let existing = all[paneID], existing.model === model { return existing }
        all[paneID]?.end()
        let session = TerminalSession(paneID: paneID, model: model)
        all[paneID] = session
        return session
    }

    static func end(_ paneID: PaneID) { all[paneID]?.end() }

    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static var userShellName: String { ShellLaunch.name(of: ShellLaunch.shell(environment: environment)) }

    private init(paneID: PaneID, model: BrowserModel) {
        self.paneID = paneID
        self.model = model
        shell = ShellLaunch.shell(environment: Self.environment)
        shellName = ShellLaunch.name(of: shell)
        view.terminalDelegate = self
        view.setAccessibilityIdentifier("terminal.screen")
        view.onLayout = { [weak self] in self?.start() }
    }

    var pid: pid_t? { process?.pid }
    var isRunning: Bool { process != nil && process?.exitStatus == nil }

    /// Start the shell in the pane's folder, once, as soon as the screen knows its size.
    private func start() {
        guard !started, let pane = model?.pane(paneID), !pane.listsFolder else { return }
        started = true
        startedAt = .now
        let services = AppServices.shared.environment
        // a folder that is gone (a session from before) opens at its nearest parent, as the file panes do
        let folder = SessionSanitizer.reopenFolder(pane.path, home: services.home) { url in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
        }.path
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        let terminal = view.getTerminal()
        let process = ShellProcess(
            executable: shell, argv: [ShellLaunch.loginName(of: shell)],
            environment: ShellLaunch.environment(
                base: Self.environment, shell: shell, folder: folder, home: services.home.path, version: version,
                isolated: services.isE2E),
            folder: folder, columns: terminal.cols, rows: terminal.rows)
        guard let process else {
            view.feed(text: String(localized: "Super Explorer could not start \(shell).") + "\r\n")
            return
        }
        self.process = process
        process.onData = { [weak self] bytes in self?.received(bytes) }
        process.onExit = { [weak self] status in self?.exited(status) }
    }

    private func received(_ bytes: [UInt8]) {
        view.feed(byteArray: bytes[...])
        // a `cd` always ends in output (the next prompt): ask where the shell is once it has been quiet for a moment
        guard folderCheck == nil else { return }
        folderCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            folderCheck = nil
            followShellFolder()
        }
    }

    private func followShellFolder() {
        guard let model, let pane = model.pane(paneID), !pane.listsFolder, let cwd = process?.workingDirectory else { return }
        let actual = URL(fileURLWithPath: cwd, isDirectory: true)
        guard actual.realPath != pane.path.realPath else { return }
        // the system names the real path (/private/tmp/…): a folder under home is named from home as the app spells it
        let home = AppServices.shared.environment.home
        let realHome = home.realPath
        var folder = actual
        if cwd == realHome {
            folder = home
        } else if cwd.hasPrefix(realHome + "/") {
            folder = home.appendingPathComponent(String(cwd.dropFirst(realHome.count + 1)), isDirectory: true)
        }
        model.setTerminalFolder(paneID, folder)
    }

    private func exited(_ status: Int32) {
        // a shell that fails at once (a broken startup file) leaves its words on screen instead of vanishing with them
        if status != 0, startedAt.duration(to: .now) < .seconds(2) {
            view.feed(text: "\r\n" + String(localized: "[Process completed]") + "\r\n")
            return
        }
        let model = model
        let id = paneID
        end()
        // the panes are rearranged under the user: a name being typed in one of them is kept first, as SP1's ✕ keeps it
        if let window = AppServices.shared.windows.controllers.first(where: { $0.context.model === model })?.context {
            SplitActions.finishEditing(in: window)
        }
        model?.closeTerminal(id)
    }

    func end() {
        folderCheck?.cancel()
        folderCheck = nil
        process?.end()
        process = nil
        view.terminalDelegate = nil
        view.onLayout = nil
        if Self.all[paneID] === self { Self.all[paneID] = nil }
    }

    /// The buffer as text, history included (the test driver).
    var text: String {
        let data = view.getTerminal().getBufferAsData()
        var text = (String(data: data, encoding: .utf8) ?? "").replacingOccurrences(of: "\0", with: " ")
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    /// The rows on screen right now (the test driver).
    var screen: [String] {
        let terminal = view.getTerminal()
        return (0..<terminal.rows).map {
            (terminal.getLine(row: $0)?.translateToString(trimRight: true) ?? "").replacingOccurrences(of: "\0", with: " ")
        }
    }
}

extension TerminalSession: @preconcurrency TerminalViewDelegate {
    func send(source: TerminalView, data: ArraySlice<UInt8>) { process?.write(Array(data)) }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols > 1, newRows > 0 else { return }
        let scale = view.window?.backingScaleFactor ?? 2
        process?.resize(columns: newCols, rows: newRows, width: Int(view.bounds.width * scale), height: Int(view.bounds.height * scale))
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    /// ⌘-click on a link: web addresses only — a program's output must not be able to open files or apps.
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link) { AppServices.shared.opener.openLink(url) }
    }

    // a program may not read or write the clipboard behind the user's back (Terminal.app has no OSC 52 either)
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
}
