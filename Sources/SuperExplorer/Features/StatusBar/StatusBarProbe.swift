import AppKit
import Foundation
import Synchronization
import SuperExplorerCore

/// What the driver's `state` says about the status bar (`features.status-bar`) and the e2e-only commands that size the window.
enum StatusBarProbe {
    static func snapshot() -> [String: Any] {
        let hidden = StatusBarVisibility.shared.isHidden
        guard let context = AppServices.shared.windows.focused?.context, let model = StatusBarModel.existing(for: context) else { return ["hidden": hidden] }
        let pane = context.model.activePane
        let report = model.layoutReport
        var out: [String: Any] = [
            "wording": ["left": name(report.wording.left), "right": name(report.wording.right)],
            "barWidth": Double(report.barWidth),
            "centerUsed": report.centerUsed,
            "listsFolder": model.listsFolder(pane),
            "hidden": hidden,
            "following": model.isFollowing,
            "sizing": model.isSizing,
            "backgroundSums": model.backgroundSums,
            "volumeRefreshes": model.volumeRefreshes,
            "seams": [
                "groups": StatusBarSeams.shared.groupCount?(context.paneContext(pane.id)) ?? NSNull(),
                "folderSizes": StatusBarSeams.shared.folderSizes != nil,
            ] as [String: Any],
        ]
        if let w = report.widths {
            out["widths"] = [
                "leftFull": Double(w.leftFull), "leftShort": Double(w.leftShort), "rightFull": Double(w.rightFull),
                "rightShort": Double(w.rightShort), "rightHidden": Double(w.rightHidden),
            ]
        }
        if let s = model.selectionSummary {
            out["selection"] = [
                "files": s.files, "folders": s.folders, "fileBytes": s.fileBytes, "folderBytes": s.folderBytes,
                "unmeasuredFolders": s.unmeasuredFolders, "unlisted": s.unlisted,
                "text": StatusText.selectionSize(s) ?? "",
                // the size drawn belongs to the selection drawn (never one selection's total next to another's count)
                "current": model.summarizedSelection == pane.selection,
            ] as [String: Any]
        }
        if let volume = VolumesStore.shared.volume(for: pane.path) {
            out["volume"] = [
                "name": volume.name, "available": volume.available ?? -1, "total": volume.total ?? -1,
                "full": StatusText.volume(name: volume.name, available: volume.available, total: volume.total) ?? "",
                "short": StatusText.volume(name: volume.name, available: volume.available, total: volume.total, short: true) ?? "",
            ] as [String: Any]
        }
        out["fs1Requests"] = fake?.state.withLock { $0.requested.map(\.path) } ?? []
        if let target = model.crumbTarget(pane) {
            out["crumbTarget"] = target.path
            out["crumbFrames"] = model.crumbFrames.mapValues { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] }
        }
        out["itemText"] = StatusText.items(context.model.paneEntries(pane.id).entries.count, groups: StatusBarSeams.shared.groupCount?(context.paneContext(pane.id)) ?? 0)
        return out
    }

    private static func name(_ left: StatusFit.Left) -> String { left == .full ? "full" : "short" }
    private static func name(_ right: StatusFit.Right) -> String {
        switch right {
        case .full: return "full"
        case .short: return "short"
        case .hidden: return "hidden"
        }
    }

    /// e2e only: a stand-in for FS1 that records what the status bar asks it to measure and answers on command.
    final class FakeFolderSizes: FolderSizeSource {
        struct State {
            var sizes: [URL: Int64] = [:]
            var requested: [URL] = []
        }
        let state = Mutex(State())
        func measuredSize(of folder: URL) -> Int64? { state.withLock { $0.sizes[folder] } }
        func requestMeasurement(of folders: [URL]) { state.withLock { $0.requested.append(contentsOf: folders) } }
        /// "Finish" every folder asked for so far: each weighs `bytes`; tells the status bar like FS1 would.
        func answerRequests(bytes: Int64) {
            state.withLock { state in for folder in state.requested { state.sizes[folder] = bytes } }
            NotificationCenter.default.post(name: StatusBarSeams.folderSizesDidChange, object: nil)
        }
    }
    @MainActor static var fake: FakeFolderSizes?

    /// e2e only (never registered outside `SE_E2E=1`): stand-ins for the seams G1 and FS1 will fill, so the bar's side of them is tested now.
    @MainActor static func registerE2ECommands(in app: AppRegistry) {
        guard AppServices.shared.environment.isE2E else { return }
        // the seams other stories fill, exercised without them: "7 items, 3 groups" (G1) and measured folders (FS1)
        app.commands.add(Command(id: "status.e2e.groups-3", order: 900, title: "Pretend there are 3 groups", run: { _ in StatusBarSeams.shared.groupCount = { _ in 3 } }))
        app.commands.add(Command(id: "status.e2e.groups-off", order: 900, title: "Pretend there are no groups", run: { _ in StatusBarSeams.shared.groupCount = nil }))
        app.commands.add(
            Command(
                id: "status.e2e.fs1-install", order: 900, title: "Pretend FS1 exists",
                run: { _ in
                    let source = FakeFolderSizes()
                    fake = source
                    StatusBarSeams.shared.folderSizes = source
                }))
        app.commands.add(Command(id: "status.e2e.fs1-answer", order: 900, title: "FS1 has measured the folders asked for", run: { _ in fake?.answerRequests(bytes: 2_000_000) }))
    }
}
