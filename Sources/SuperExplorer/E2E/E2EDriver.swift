import AppKit
import Foundation
import SuperExplorerCore

/// The in-process test driver (started under `SE_E2E=1`). It answers JSON-line requests from `E2EKit` on a Unix socket:
/// `state`, `elements`, `click`, `key`, `type`, `menu`, `command`, `screenshot`, `tokens`, `quit`. It needs no macOS
/// permission (no Accessibility, no Screen Recording) because it never leaves the process: it reads the accessibility tree
/// through the `NSAccessibility` API, synthesises real `NSEvent`s and renders its own windows.
///
/// Wire format: request `{"id": 1, "cmd": "click", ...params}` → response `{"id": 1, "ok": true, "result": …}` or
/// `{"id": 1, "ok": false, "error": "…"}`. See CLAUDE.md for every command's parameters.
final class E2EDriver {
    private let socketPath: String
    private var server: E2ESocketServer?
    private var parentWatch: DispatchSourceProcess?

    init(socketPath: String) { self.socketPath = socketPath }

    func start() {
        let server = E2ESocketServer(path: socketPath) { [self] line in
            await handle(line)
        }
        do {
            try server.start()
            self.server = server
        } catch {
            // an e2e app nobody can drive is of no use to its test and would only linger: say why and leave
            FileHandle.standardError.write(Data("e2e: the test driver cannot listen on \(socketPath): \(error)\n".utf8))
            exit(2)
        }
    }

    func stop() {
        server?.stop()
        parentWatch?.cancel()
        parentWatch = nil
    }

    /// A test process that dies (a crash, a ^C) cannot quit its app. `E2EKit` passes its own PID as `SE_E2E_PARENT_PID`;
    /// the app watches it and exits when it is gone, so a crashed suite never leaves apps running on the machine.
    /// The kernel tells us (a process source on a background queue), so this works at once and also while the main
    /// thread is busy — inside a modal context menu, a sheet's run loop or a long layout.
    func watchParent() {
        guard let raw = ProcessInfo.processInfo.environment["SE_E2E_PARENT_PID"], let parent = pid_t(raw), parent > 1 else { return }
        let socketPath = self.socketPath
        let leave: @Sendable () -> Void = {
            unlink(socketPath)
            exit(0)
        }
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler(handler: leave)
        source.resume()
        parentWatch = source
        // it may have gone before the source existed (no event comes for that)
        if kill(parent, 0) != 0, errno == ESRCH { leave() }
    }

    struct DriverError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    // MARK: dispatch

    private func handle(_ line: Data) async -> Data {
        var response: [String: Any] = [:]
        do {
            guard let request = try JSONSerialization.jsonObject(with: line) as? [String: Any], let cmd = request["cmd"] as? String
            else { throw DriverError("request is not a JSON object with a 'cmd'") }
            if let id = request["id"] { response["id"] = id }
            let result = try await run(cmd, request)
            response["ok"] = true
            response["result"] = result
        } catch {
            response["ok"] = false
            response["error"] = "\(error)"
        }
        return FiniteJSON.data(response) ?? Data(#"{"ok":false,"error":"unserialisable response"}"#.utf8)
    }

    private func run(_ cmd: String, _ p: [String: Any]) async throws -> Any {
        switch cmd {
        case "ping": return "pong"
        case "state": return stateJSON(light: (p["light"] as? Bool) ?? false)
        case "elements": return try elementsJSON(window: try window(p), verbose: (p["verbose"] as? Bool) ?? false)
        case "click": return try await click(p)
        case "drag": return try await drag(p)
        case "swipe": return try await swipe(p)
        case "key": return try await key(p)
        case "type": return try await type(p)
        case "menu": return try menu(p)
        case "toolbarMenu": return try toolbarMenu(p)
        case "contextMenu": return try contextMenu(p)
        case "command": return try command(p)
        case "screenshot": return try await screenshot(p)
        case "setFrame": return try setFrame(p)
        case "moveTab": return try moveTab(p)
        case "tokens": return try tokens(p)
        case "press": return try await press(p)
        case "popUp": return try await popUp(p)
        case "quit":
            // from a run-loop timer, not from a Swift task or a main-queue block: `terminate` waits inside AppKit (a nested run loop)
            // when the delegate answered "later", and a main-queue block that is still running there would keep the main queue — and with
            // it every main-actor task, the delegate's included — from running until the quit is over. A real ⌘Q is an event, which is fine.
            let timer = Timer(timeInterval: 0.05, repeats: false) { _ in MainActor.assumeIsolated { NSApp.terminate(nil) } }  // fires on the main run loop
            RunLoop.main.add(timer, forMode: .common)
            return "bye"
        default: throw DriverError("unknown command '\(cmd)'")
        }
    }

    // MARK: windows

    /// The window (tab) a request means. `"window": <index>` is a visible window — a native tab group, in the order `state`
    /// lists them — and `"tab": <index>` one of its tabs in tab-bar order; either alone, or none, means the focused window's
    /// selected tab. (A window's non-selected tabs are not on screen, so clicks and screenshots mean the selected one.)
    func controller(_ p: [String: Any]) throws -> BrowserWindowController {
        let windows = AppServices.shared.windows
        let groups = windows.tabGroups
        var group: [BrowserWindowController]
        if let index = p["window"] as? Int {
            guard index >= 0, index < groups.count else { throw DriverError("no window \(index)") }
            group = groups[index]
        } else {
            guard let focused = windows.focused else { throw DriverError("no window is open") }
            group = windows.tabs(of: focused)
            if p["tab"] == nil { return focused }
        }
        if let tab = p["tab"] as? Int {
            guard tab >= 0, tab < group.count else { throw DriverError("no tab \(tab) in that window (it has \(group.count))") }
            return group[tab]
        }
        return group.first { windows.selectedTab(of: $0) === $0 } ?? group[0]
    }

    /// The window a request means. `"windowNumber": <n>` names one that is not a browser window — a popover or panel the app shows
    /// (G1's group popover: `state` reports its number) — and then click / press / key / type / elements / screenshot act on it.
    func window(_ p: [String: Any]) throws -> NSWindow {
        if let number = p["windowNumber"] as? Int {
            guard let window = NSApp.window(withWindowNumber: number), window.isVisible else { throw DriverError("no visible window number \(number)") }
            return window
        }
        // `"target": "<name>"`: a window that is not a browser window and that a feature registered (`E2EAuxiliaryWindows`: the transfers popover)
        if let target = p["target"] as? String {
            guard let aux = E2EAuxiliaryWindows.window(named: target) else { throw DriverError("no window named '\(target)' is open") }
            return aux
        }
        guard let window = try controller(p).window else { throw DriverError("window has no NSWindow") }
        // `"sheet": true` means the sheet that window shows (LB1's setup sheet): its own tree, its own clicks and keys
        if (p["sheet"] as? Bool) == true {
            guard let sheet = window.attachedSheet else { throw DriverError("that window shows no sheet") }
            return sheet
        }
        return window
    }

    /// Let the run loop turn (posted events dispatch, observation loops re-run, SwiftUI updates).
    func settle(_ milliseconds: Int = 40) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }
}
