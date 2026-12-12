import AppKit
import SuperExplorerCore

/// The Drop Stack's actions: collect the selection, and move or copy the whole stack into a folder the user picks.
@MainActor
enum DropStackActions {
    /// What the folder picker was last asked (the test state reports it: which button, how many items).
    private(set) static var lastAsk: [String: Any] = [:]

    /// Would "Add to Drop Stack" add anything: is something selected that the stack does not hold yet? (Asked at every menu validation:
    /// it stops at the first such entry, so ⌘A in a folder of 100,000 files costs nothing.)
    static func canAdd(_ ctx: CommandContext) -> Bool {
        guard !DropStackVisibility.shared.isHidden else { return false }
        let store = DropStackStore.shared
        return ctx.selection.contains { !store.contains($0.url) }
    }

    /// Right-click ▸ Add to Drop Stack / File ▸ Add to Drop Stack: the selected items. (P1's "Add to Drop Stack" button runs the command
    /// `dropstack.add` in the same way; code that already holds URLs calls `DropStackStore.shared.add(_:)`.)
    static func addSelection(_ ctx: CommandContext) {
        DropStackStore.shared.add(ctx.selection.map(\.url))
    }

    /// "Move all to…" / "Copy all to…": ask for the folder (a sheet on the window), then move or copy.
    static func chooseAndTransfer(_ mode: DropStackMode, in context: WindowContext) {
        let store = DropStackStore.shared
        guard !store.busy else { return }
        let count = store.available.count
        guard count > 0 else { return }
        lastAsk = ["mode": mode == .move ? "move" : "copy", "count": count]
        DropStackFolderPicker.choose(mode: mode, count: count, startingIn: context.model.activePane.path, window: context.window) { folder in
            guard let folder else {
                lastAsk["picked"] = ""
                return
            }
            lastAsk["picked"] = folder.path
            Task { await store.transfer(mode, into: folder, window: context) }
        }
    }
}

/// The folder a transfer of the stack goes to: a system open panel (folders only) as a sheet on the window.
///
/// Test seam (`SE_E2E=1` only): a sheet cannot be clicked by the driver, so the panel is replaced by the file
/// `<SE_USER_DATA>/e2e-dropstack-pick.json` — `{"path": "/folder"}` is "the user chose that folder", read once and deleted; no file is "the user
/// cancelled" — the same way the launcher's app picker works.
@MainActor
enum DropStackFolderPicker {
    static func choose(mode: DropStackMode, count: Int, startingIn folder: URL, window: NSWindow?, completion: @escaping (URL?) -> Void) {
        let environment = AppServices.shared.environment
        if environment.isE2E {
            let file = environment.userData.appendingPathComponent("e2e-dropstack-pick.json")
            let picked = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0)["path"] }
            try? FileManager.default.removeItem(at: file)
            completion(picked.map { URL(fileURLWithPath: $0) })
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        let items = Formatting.itemCount(count)
        switch mode {
        case .move:
            panel.message = String(localized: "Move \(items) from the Drop Stack to…")
            panel.prompt = String(localized: "Move Here")
        case .copy:
            panel.message = String(localized: "Copy \(items) from the Drop Stack to…")
            panel.prompt = String(localized: "Copy Here")
        }
        if let window {
            panel.beginSheetModal(for: window) { response in completion(response == .OK ? panel.url : nil) }
        } else {
            completion(panel.runModal() == .OK ? panel.url : nil)
        }
    }
}
