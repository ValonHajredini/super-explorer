import AppKit
import SuperExplorerCore
import SwiftTerm

/// One shell's screen and process. It lives **outside the pane's view controller**, keyed by the shell (TM3): a pane that is rebuilt
/// or moved keeps its shells; a shell ends when it is closed, its pane is closed or stops being a terminal, its tab or window closes,
/// or the app quits. A terminal pane that was never split has one shell, and that shell's id is the pane's id (`init(pane:)`).
final class TerminalSession {
    let shellID: TerminalShellID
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

    // MARK: following (TM2)

    /// Which of our hooks this shell has; `nil` = none, and it is never typed into.
    private var integration: ShellIntegration.Kind?
    private let secret = UUID().uuidString
    private var follow: TerminalFollow
    /// A primary prompt is up (the hooks said so) and no Return has been pressed since.
    private(set) var atPrompt = false
    /// Nothing typed since the last Return / ⌃C — what bash, whose line we cannot ask about, needs before it is typed into.
    private var lineClean = true
    /// Somebody has typed, pasted or dropped something: what happened before is the shell's startup, which moves no pane.
    private var userActed = false
    /// The command line the shell said it is running.
    private var runningLine: String?

    // MARK: what it starts again (TM12)

    /// What this shell is to start at its first prompt; `nil` once that is done (or given up).
    private var pendingProgram: ShellProgram?
    /// What was started for the user and when: it is not in the foreground yet for a moment.
    private var startedProgram: (program: ShellProgram, at: Double)?

    /// What runs here that a saved setup may start again.
    var program: ShellProgram? {
        if let pendingProgram { return pendingProgram }
        guard started, let process, isRunning else { return started ? nil : model?.pane(paneID)?.programs[shellID.raw] }
        if let job = process.foregroundJob {
            return RunningPrograms.program(group: job, line: runningLine, folder: process.workingDirectory, shell: shellID)
        }
        if let startedProgram, Self.now - startedProgram.at < 10 { return startedProgram.program }
        return nil
    }

    /// Start what the setup's shell was running, once, at an empty prompt — and not at all when the user was quicker.
    private func startPendingProgram() {
        guard let program = pendingProgram, let integration else { return pendingProgram = nil }
        let began = Self.now
        Task { [weak self] in
            // the prompt's mark comes a moment before the line editor
            var patience = Self.now + 5
            while let self, pendingProgram != nil, isRunning, !userActed, Self.now < patience {
                if atPrompt, let process, process.foregroundJob == nil, !process.readsWholeLines {
                    // an agent that was just quit (an update: a second ago) leaves its conversation only when its own hooks are done (TM13)
                    if RunningPrograms.isStillOpen(program) {
                        patience = min(Self.now + 5, began + 60)
                        try? await Task.sleep(for: .milliseconds(500))
                        continue
                    }
                    guard let bytes = ShellIntegration.run(RunningPrograms.line(toStart: program), kind: integration) else { break }
                    atPrompt = false
                    startedProgram = (program, Self.now)
                    pendingProgram = nil
                    process.write(bytes)
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            self?.pendingProgram = nil
        }
    }

    // MARK: activity (TM6)

    /// What this shell is doing, for its setup's chip: the rules and their clock are Core's `ShellActivity`.
    private var tracker = ShellActivity()
    /// When the status query was last answered: a program that asks in a loop is not answered in a loop.
    private var lastStatusReply: Double?
    /// Status reports taken / queries answered (the test driver).
    private(set) var statusReports = 0
    private(set) var statusReplies = 0

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Every session, by shell.
    private(set) static var all: [TerminalShellID: TerminalSession] = [:]

    static func session(for shellID: TerminalShellID, in paneID: PaneID, model: BrowserModel) -> TerminalSession {
        if let existing = all[shellID], existing.model === model { return existing }
        all[shellID]?.end()
        let session = TerminalSession(shellID: shellID, paneID: paneID, model: model)
        all[shellID] = session
        return session
    }

    /// The sessions of a pane's shells, in reading order (a shell whose screen is not made yet has none).
    static func sessions(inPane pane: PaneState) -> [TerminalSession] { pane.shells.compactMap { all[$0] } }

    static func end(_ shellID: TerminalShellID) { all[shellID]?.end() }

    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static var userShellName: String { ShellLaunch.name(of: ShellLaunch.shell(environment: environment)) }

    private init(shellID: TerminalShellID, paneID: PaneID, model: BrowserModel) {
        self.shellID = shellID
        self.paneID = paneID
        self.model = model
        shell = ShellLaunch.shell(environment: Self.environment)
        shellName = ShellLaunch.name(of: shell)
        let folder = model.pane(paneID)?.folder(ofShell: shellID)
        follow = TerminalFollow(shellFolder: folder?.realPath ?? "")
        // where the pane beside it is now: only what it does from here on is a move
        let target = followTarget
        _ = follow.paneShows(target, folder: target.flatMap { model.pane($0)?.path.realPath }, follow: false)
        view.terminalDelegate = self
        view.setAccessibilityIdentifier("terminal.screen")
        view.onLayout = { [weak self] in self?.start() }
        view.onMenuAction = { [weak self] action in self?.menuAction(action) }
        view.canCloseSplit = { [weak self] in self?.model?.pane(self?.paneID ?? PaneID())?.hasSplitShells == true }
    }

    // MARK: which shell of the pane this is (TM3)

    /// Only the pane's primary shell (the one with the pane's id until it is closed) follows the file pane beside the terminal and tells
    /// the header where it is (TM2); the others never move a file pane and are never typed into.
    var isPrimary: Bool { model?.pane(paneID)?.primaryShell == shellID }

    /// The file pane the primary shell follows; `nil` for the others.
    private var followTarget: PaneID? { isPrimary ? model?.activeTab.followTarget(of: paneID) : nil }

    /// The folder this shell is in as the model knows it: the pane's for the primary shell.
    var folder: URL? { model?.pane(paneID)?.folder(ofShell: shellID) }

    /// A line of the right-click menu that is about the shells (TM3).
    private func menuAction(_ action: TerminalPaneView.MenuAction) {
        guard let model, let window = AppServices.shared.windows.controllers.first(where: { $0.context.model === model })?.context
        else { return }
        let context = window.commandContext(paneID: paneID)
        switch action {
        case .splitRight: TerminalActions.split(.columns, shell: shellID, in: context)
        case .splitDown: TerminalActions.split(.rows, shell: shellID, in: context)
        case .closeSplit: TerminalActions.closeSplit(shell: shellID, in: context)
        }
    }

    /// The pane's primary shell is another one now (the primary was closed): this one starts following from where it stands.
    func primaryChanged(to primary: Bool, target: PaneID?, folder: URL?) {
        guard primary != wasPrimary else { return }
        wasPrimary = primary
        guard primary else { return }
        follow = TerminalFollow(shellFolder: (self.folder ?? folder)?.realPath ?? "")
        _ = follow.paneShows(target, folder: folder?.realPath, follow: false)
    }

    private var wasPrimary = true

    var pid: pid_t? { process?.pid }
    var isRunning: Bool { process != nil && process?.exitStatus == nil }

    /// Start the shell in the pane's folder, once, as soon as the screen knows its size.
    private func start() {
        guard !started, let pane = model?.pane(paneID), pane.isTerminal, let shellFolder = pane.folder(ofShell: shellID) else { return }
        started = true
        startedAt = .now
        wasPrimary = pane.primaryShell == shellID
        let services = AppServices.shared.environment
        // a folder that is gone (a session from before) opens at its nearest parent, as the file panes do
        let folder = SessionSanitizer.reopenFolder(shellFolder, home: services.home) { url in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
        }.path
        // not in another folder than the one it ran in
        if folder == shellFolder.path { pendingProgram = pane.programs[shellID.raw] }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        let terminal = view.getTerminal()
        var environment = ShellLaunch.environment(
            base: Self.environment, shell: shell, folder: folder, home: services.home.path, version: version,
            isolated: services.isE2E)
        var argv = [ShellLaunch.loginName(of: shell)]
        if let setup = hooks() {
            argv = setup.argv
            environment.merge(setup.environment) { _, ours in ours }
        }
        follow = TerminalFollow(shellFolder: URL(fileURLWithPath: folder, isDirectory: true).realPath)
        let target = followTarget
        _ = follow.paneShows(target, folder: target.flatMap { model?.pane($0)?.path.realPath }, follow: false)
        terminal.registerOscHandler(code: ShellIntegration.osc) { [weak self] data in
            MainActor.assumeIsolated { self?.marked(String(decoding: data, as: UTF8.self)) }
        }
        terminal.registerOscHandler(code: AgentStatus.osc) { [weak self] data in
            MainActor.assumeIsolated { self?.statusSaid(data) }
        }
        let process = ShellProcess(
            executable: shell, argv: argv, environment: environment, folder: folder, columns: terminal.cols, rows: terminal.rows)
        guard let process else {
            view.feed(text: String(localized: "Super Explorer could not start \(shell).") + "\r\n")
            return
        }
        self.process = process
        process.onData = { [weak self] bytes in self?.received(bytes) }
        process.onExit = { [weak self] status in self?.exited(status) }
    }

    private func received(_ bytes: [UInt8]) {
        tracker.output(now: Self.now)
        view.show(bytes)
        // a `cd` always ends in output (the next prompt): ask where the shell is once it has been quiet for a moment
        guard folderCheck == nil else { return }
        folderCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            folderCheck = nil
            followShellFolder()
            Self.activityDidSettle()
        }
    }

    /// Write our hooks and say how the shell is started with them.
    private func hooks() -> ShellIntegration.Setup? {
        let services = AppServices.shared.environment
        let root = services.userData.appendingPathComponent("shell-integration", isDirectory: true)
        guard
            let setup = ShellIntegration.setup(
                shell: shell, root: root.path, userZDOTDIR: services.isE2E ? nil : Self.environment["ZDOTDIR"], secret: secret)
        else { return nil }
        do {
            try ShellIntegration.write(to: root)
        } catch {
            FileHandle.standardError.write(Data("terminal: no shell integration: \(error)\n".utf8))
            return nil
        }
        integration = ShellIntegration.kind(of: shell)
        return setup
    }

    private func marked(_ payload: String) {
        switch ShellIntegration.mark(payload, secret: secret) {
        case .prompt:
            atPrompt = true
            runningLine = nil
            Self.activityDidSettle()
            // after the screen has taken the output in: a `cd` has happened by now
            Task { [weak self] in self?.promptShown() }
        case .command(let line):
            atPrompt = false
            runningLine = line
            Self.activityDidSettle()
        case .refused:
            atPrompt = true
            follow.refused()
        case nil:
            break
        }
    }

    private func promptShown() {
        if pendingProgram != nil { startPendingProgram() }
        followShellFolder()
        // the pane moved again while a `cd` was on its way
        guard isPrimary, follow.takePending() != nil, let target = followTarget, let folder = model?.pane(target)?.path
        else { return }
        ask(folder, real: folder.realPath)
    }

    /// Where the shell is now: the pane's title says so, and — when the user's own `cd` moved it — the file pane goes too.
    private func followShellFolder() {
        guard let model, let pane = model.pane(paneID), pane.isTerminal, let cwd = process?.workingDirectory,
            let here = pane.folder(ofShell: shellID)
        else { return }
        let real = URL(fileURLWithPath: cwd, isDirectory: true).realPath
        let target = followTarget
        let beside = target.flatMap { model.pane($0)?.path }
        // the system names the real path (/private/tmp/…): name it as the app already spells it
        let folder = TerminalFolder.spelled(
            cwd: cwd, known: [beside, here, pane.path, AppServices.shared.environment.home].compactMap { $0 }, realPath: \.realPath)
        if real != here.realPath { model.setTerminalShellFolder(in: paneID, shell: shellID, folder) }
        // a shell that is not the pane's own only says where it is: it never moves a file pane
        guard isPrimary else { return }
        if follow.shellMoved(to: real, paneIsAt: beside?.realPath, follow: TerminalSettings.shared.follow, userActed: userActed),
            let target
        {
            model.navigate(target, to: folder, byUser: false)
        }
    }

    /// The pane this terminal follows is `target`, showing `folder` (the window's observation says so after every change).
    func paneShows(_ target: PaneID?, folder: URL?) {
        guard isPrimary else { return }
        let real = folder?.realPath
        guard let wanted = follow.paneShows(target, folder: real, follow: TerminalSettings.shared.follow), let folder else { return }
        ask(folder, real: wanted)
    }

    /// Ask the shell to go to `folder` — only while it waits for a command; a move it cannot be told now is not made up for later.
    private func ask(_ folder: URL, real: String, retries: Int = 4) {
        guard isPrimary, let integration, let process, isRunning else { return }
        if follow.requested != nil, !atPrompt {
            follow.askLater(real)
            return
        }
        guard atPrompt, process.foregroundJob == nil, integration == .zsh || lineClean,
            let bytes = ShellIntegration.request(folder: folder.path, kind: integration)
        else { return }
        // sent only while a line editor has the terminal: never into a `read`, nor to a shell without an editor (`unsetopt zle`),
        // where the folder's name would sit on the line for the next Return to run. The prompt's mark comes a moment before the
        // editor does: look again shortly, if the pane still shows that folder
        if process.readsWholeLines {
            guard retries > 0 else { return }
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, let model, let target = followTarget, model.pane(target)?.path == folder
                else { return }
                ask(folder, real: real, retries: retries - 1)
            }
            return
        }
        follow.asked(real)
        atPrompt = false
        process.write(bytes)
    }

    /// What the user sends to the shell: keys, pastes, drops (and the terminal's answers to a program's questions, left out).
    private func typed(_ data: ArraySlice<UInt8>) {
        // cursor position and device reports are the screen answering, not the user
        if data.count > 3, data.starts(with: [0x1B, 0x5B]), let last = data.last, "Rcny".utf8.contains(last) { return }
        userActed = true
        tracker.typed(now: Self.now)
        if data.contains(13) || data.contains(10) { atPrompt = false }
        lineClean = data.last == 13 || data.last == 10 || (data.count == 1 && data.first == 3)
    }

    /// A shell's state may have changed (a prompt or a command line was marked, its output settled, it ended): whoever shows what is
    /// busy (the footer's setup chips, TM5) looks again. Rare — never per byte of output.
    static func activityDidSettle() { NotificationCenter.default.post(name: .terminalActivityDidSettle, object: nil) }

    // MARK: activity (TM6)

    /// A program speaks OSC 7501 (Claude Code's status reports, `AgentStatus`): its query is answered so that it starts reporting,
    /// its reports say whether it works, waits for the user or is done.
    ///
    /// The answer is a fixed text and goes only to a program that has the terminal — never onto the shell's own command line, where a
    /// file that was merely printed (`cat`) could otherwise leave it — and at most four times a second.
    private func statusSaid(_ payload: ArraySlice<UInt8>) {
        switch AgentStatus.parse(payload) {
        case .query:
            let now = Self.now
            guard let process, isRunning, process.foregroundJob != nil, lastStatusReply.map({ now - $0 >= 0.25 }) ?? true else { return }
            lastStatusReply = now
            statusReplies += 1
            process.write(AgentStatus.reply)
        case .report(let report):
            statusReports += 1
            tracker.reported(report, now: Self.now)
            Self.activityDidSettle()
        case nil:
            break
        }
    }

    /// What has the terminal now, as the activity rules ask: a command that left the terminal as the shell set it up, a program
    /// that reads its own keys, or the shell.
    private var job: ShellActivity.Job {
        guard let process, isRunning else { return .none }
        if process.foregroundJob != nil { return process.readsWholeLines ? .command : .interactive }
        // a builtin (`read`, a loop) runs in the shell itself — the same test as `runningCommand`
        if runningLine != nil, !atPrompt, process.readsWholeLines { return .command }
        return .none
    }

    /// Look at the shell: what it is doing now. `seen` = its tab is in front of the user at this moment, which is what ends "finished".
    func lookAtActivity(seen: Bool) -> TerminalActivity {
        let now = Self.now
        let job = job
        tracker.observe(job: job, processor: job == .command ? process?.processorTime : nil, now: now)
        if seen { tracker.seen(now: now) }
        return tracker.activity(now: now)
    }

    /// What the program that waits is asking, in its own words ("" when it did not say).
    var activityNote: String { tracker.agentMessage }

    /// What the program reported last and who it is (the test driver).
    var statusReport: [String: Any] {
        ["state": tracker.reportedState, "app": tracker.agentApp, "kind": tracker.agentKind, "message": tracker.agentMessage,
         "reports": statusReports, "replies": statusReplies]
    }

    /// Is something running in this shell? Exactly what the question before closing asks (`runningCommand`): a foreground job, or a
    /// zsh command line that runs while no line editor has the terminal (`read`, a loop); background and stopped jobs do not count.
    var isBusy: Bool { runningCommand != nil }

    /// What is running in the terminal, for the question before it is closed; `nil` = nothing.
    var runningCommand: String? {
        let line = runningLine.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        if let job = process?.foregroundJob { return line ?? ShellProcess.commandLine(ofGroup: job) ?? shellName }
        // a builtin (`read`, a loop) runs in the shell itself: zsh said a line is running and its line editor has not taken the
        // terminal back (a shell that replaced itself, `source … && exec zsh`, is at its editor again and is not busy)
        if runningLine != nil, !atPrompt, process?.readsWholeLines == true { return line ?? shellName }
        return nil
    }

    private func exited(_ status: Int32) {
        // a shell that fails at once (a broken startup file) leaves its words on screen instead of vanishing with them
        if status != 0, startedAt.duration(to: .now) < .seconds(2) {
            view.feed(text: "\r\n" + String(localized: "[Process completed]") + "\r\n")
            return
        }
        let model = model
        let id = paneID, shell = shellID
        end()
        // `exit` closes THIS shell: its sibling takes the room, and the last shell closes the pane as TM1's does
        // (the pane's view takes the keyboard to the shell that took its place: `TerminalViewController`). A file's name that is being typed
        // beside it goes on: it was saved half typed, and the other half went to the list (X28, `SplitGridView.apply`)
        model?.closeTerminalShell(in: id, shell: shell)
    }

    func end() {
        folderCheck?.cancel()
        folderCheck = nil
        process?.end()
        process = nil
        view.terminalDelegate = nil
        view.onLayout = nil
        view.onMenuAction = nil
        if Self.all[shellID] === self { Self.all[shellID] = nil }
        Self.activityDidSettle()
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
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        typed(data)
        process?.write(Array(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols > 1, newRows > 0 else { return }
        let scale = view.window?.backingScaleFactor ?? 2
        process?.resize(columns: newCols, rows: newRows, width: Int(view.bounds.width * scale), height: Int(view.bounds.height * scale))
    }

    /// The title is shown nowhere (the pane's header names the shell and its folder); its first glyph says whether a program
    /// that does not report its status is working (`ShellActivity.titled`).
    func setTerminalTitle(source: TerminalView, title: String) {
        let before = tracker
        tracker.titled(title, now: Self.now)
        if tracker != before { Self.activityDidSettle() }
    }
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
