import AppKit
import SuperExplorerCore

/// What the test driver sees of folder sizes (`state.features["folder-size"]`): the setting, the focused window's disk card (the same
/// words the card shows — from `FolderSizeCardModel`), the walks (running, started, finished, cancelled, the most at once), the
/// watcher and the Size cells of the rows on screen.
enum FolderSizeProbe {
    @MainActor static func state() -> [String: Any] {
        let store = FolderSizeStore.shared
        let stats = store.stats
        var out: [String: Any] = [
            "showInList": FolderSizeSettings.shared.showInList,
            "running": store.runningFolders.map(\.path).sorted(),
            "results": store.resultCount,
            "walks": [
                "started": stats.started, "finished": stats.finished, "cancelled": stats.cancelled, "stopped": stats.stopped, "peak": stats.peak,
                "waitingAtGate": FolderSizeWalkGate.shared.waitingCount,
            ],
            "held": FolderSizeWalkGate.shared.isHeld, "holds": FolderSizeWalkGate.shared.holds,
            "watch": [
                "roots": store.watchedRoots, "live": store.liveWatchedRoots, "batches": store.watchBatches,
                "invalidations": store.invalidations,
            ],
            "resorts": FolderSizeCoordinator.shared.resorts,
            "version": store.version,
        ]
        guard let context = AppServices.shared.windows.focused?.context else { return out }
        let model = context.model
        let active = model.activePane
        if let volume = VolumeList.volume(for: active.path.path, in: VolumesStore.shared.volumes),
            let card = FolderSizeCardModel.make(context: context, volume: volume)
        {
            var diskCard: [String: Any] = [
                "kind": card.kind == .selected ? "selected" : "current", "path": card.path, "kicker": card.kicker, "name": card.name,
                "size": card.size, "legend": card.legend ?? "", "calculating": card.isCalculating, "needsCalculate": card.needsCalculate,
                "volume": volume.name,
            ]
            if let segments = card.segments {
                diskCard["usedPercent"] = (segments.used * 1000).rounded() / 10
                diskCard["slicePercent"] = (segments.highlight * 1000).rounded() / 10
                diskCard["tooSmall"] = segments.highlightTooSmall
            }
            out["diskCard"] = diskCard
        }
        // the Size cells of the folder rows that are on screen, and how the list is ordered
        if let handle = ListViews.handle(for: active.id) {
            var cells: [String: String] = [:]
            var order: [String] = []
            for entry in handle.visibleEntries() where entry.isDirectoryOnDisk {
                cells[entry.name] = FolderSizeFeature.cellText(for: entry) ?? Formatting.folderSizePlaceholder
                order.append(entry.name)
            }
            out["visibleFolders"] = order
            out["cells"] = cells
        }
        return out
    }
}
