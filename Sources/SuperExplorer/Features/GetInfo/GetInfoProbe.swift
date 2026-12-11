import AppKit
import SuperExplorerCore
import Synchronization

/// What the test driver sees of Get Info (`state.features["get-info"]`): every window and the Inspector, with the same words the
/// window shows (they come from the model's rows, not from the screen) and the counters that prove a window works in the background.
enum GetInfoProbe {
    static func state() -> [String: Any] {
        let coordinator = GetInfoCoordinator.shared
        let windows = coordinator.controllers.enumerated().map { index, controller in
            var entry = describe(controller.model, window: controller.window)
            entry["index"] = index
            return entry
        }
        let inspector = GetInfoInspector.shared
        var inspectorState = describe(inspector.model, window: inspector.panel)
        inspectorState["shown"] = inspector.isShown
        return [
            "windows": windows,
            "count": windows.count,
            "questionsAsked": coordinator.questionsAsked,
            "walkStats": GetInfoWalkStats.shared.snapshot,
            "inspector": inspectorState,
            "sectionState": GetInfoSectionStore.shared.state.overrides.mapValues { $0 },
        ]
    }

    static func describe(_ model: GetInfoModel, window: NSWindow?) -> [String: Any] {
        var rows: [String: String] = [:]
        var secondary: [String: String] = [:]
        for row in model.generalRows + model.moreInfoRows {
            rows[row.id] = row.value
            if let second = row.secondary { secondary[row.id] = second }
        }
        let sizeState: String
        var itemsSoFar = 0
        switch model.sizeState {
        case .none: sizeState = "none"
        case .calculating(let items):
            sizeState = "calculating"
            itemsSoFar = items
        case .done: sizeState = "done"
        }
        var state: [String: Any] = [
            "targets": model.targets.map(\.path),
            "title": window?.title ?? "",
            "name": model.headerName,
            "headerLine1": model.headerLine1,
            "headerLine2": model.headerLine2 ?? "",
            "isSummary": model.isSummary,
            "hasLoaded": model.hasLoaded,
            "isGone": model.isGone,
            "rows": rows,
            "secondary": secondary,
            "sizeState": sizeState,
            "itemsSoFar": itemsSoFar,
            "size": model.sizeSummaryText,
            "sections": model.shownSections.map(\.rawValue),
            "open": model.shownSections.filter { GetInfoSectionStore.shared.isOpen($0) }.map(\.rawValue),
            "nameDraft": model.nameDraft,
            "comment": model.comment,
            "commentDraft": model.commentDraft,
            "commentsSaved": model.commentsSaved,
            "editError": model.editError ?? "",
            "editErrorSection": model.editErrorSection?.rawValue ?? "",
            "metadataLoaded": model.metadataLoaded,
            "hasPreview": model.preview != nil,
            "apps": model.apps.map { ["name": $0.name, "path": $0.url.path, "isDefault": $0.isDefault] as [String: Any] },
            "currentApp": model.currentApp?.name ?? "",
            "chosenApp": model.chosenAppID ?? "",
            "changeAllRequests": model.changeAllRequests,
            "youCan": model.youCanLine,
            "canChangePermissions": model.canChangePermissions,
            "permissions": model.permissionRows.map {
                ["class": $0.permissionClass.rawValue, "name": $0.name, "privilege": $0.privilege.title(isFolder: model.facts?.isDirectory ?? false)]
                    as [String: Any]
            },
            "contentHeight": Double(model.contentHeight),
            "reloads": model.reloads,
            "walks": model.walks,
            "walksCancelled": model.walksCancelled,
        ]
        if let facts = model.facts {
            state["path"] = facts.url.path
            state["kind"] = facts.kind
            state["locked"] = facts.isLocked
            state["hideExtension"] = facts.hasHiddenExtension
            state["mode"] = GetInfoPermissions.octal(facts.mode)
            state["isDirectory"] = facts.isDirectory
        }
        if let summary = model.summary {
            state["summary"] = ["count": summary.count, "counted": summary.counted, "folders": summary.folderCount, "kinds": summary.kinds]
        }
        if let window {
            state["windowNumber"] = window.windowNumber
            state["visible"] = window.isVisible
            state["key"] = window.isKeyWindow
            state["frame"] = ["x": window.frame.minX, "y": window.frame.minY, "width": window.frame.width, "height": window.frame.height]
        }
        return state
    }
}

/// How many folder walks started, finished and were cancelled — across windows, even after the window that asked is gone — and the
/// e2e hold that keeps a walk from starting so a test can look at "Calculating…" (and at what closing the window does to it).
/// Never held outside e2e: nothing but the test commands `get-info.test.hold-walks` / `release-walks` sets it.
nonisolated final class GetInfoWalkStats: Sendable {
    static let shared = GetInfoWalkStats()

    private struct Counts {
        var started = 0, finished = 0, cancelled = 0
        var held = false
    }

    /// Walks run on any thread; the counts are behind a lock.
    private let counts = Mutex(Counts())

    func began() { counts.withLock { $0.started += 1 } }
    func ended(cancelled wasCancelled: Bool) { counts.withLock { if wasCancelled { $0.cancelled += 1 } else { $0.finished += 1 } } }
    func hold(_ value: Bool) { counts.withLock { $0.held = value } }
    private var isHeld: Bool { counts.withLock { $0.held } }

    /// Returns when the hold is lifted (or this task is cancelled).
    func waitWhileHeld() async {
        while isHeld, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(25)) }
    }

    var snapshot: [String: Int] {
        counts.withLock { ["started": $0.started, "finished": $0.finished, "cancelled": $0.cancelled, "held": $0.held ? 1 : 0] }
    }
}
