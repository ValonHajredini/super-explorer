import AppKit
import Observation
import SuperExplorerCore

/// What the preview pane shows right now.
enum PreviewTarget: Equatable {
    /// Nothing to show yet (the current folder is still being read).
    case none
    /// Nothing is selected: the pane's own folder (Hap: "the selected one, or the current folder when nothing is selected").
    case folder(FileEntry)
    case single(FileEntry)
    case multiple([FileEntry])

    var entry: FileEntry? {
        switch self {
        case .folder(let e), .single(let e): return e
        default: return nil
        }
    }

    /// `==` without the pass over a big selection: two selections of several are the same when they are the same array (a pointer
    /// check), else they count as new — comparing 100,000 entries one by one on every listing change would hold the main thread.
    func isSame(as other: PreviewTarget) -> Bool {
        if case .multiple(let a) = self, case .multiple(let b) = other { return Self.sameArray(a, b) }
        return self == other
    }

    static func sameArray(_ a: [FileEntry], _ b: [FileEntry]) -> Bool {
        a.count == b.count && a.withUnsafeBufferPointer { pa in b.withUnsafeBufferPointer { pb in pa.baseAddress == pb.baseAddress } }
    }
}

/// The pane's observable state: what the SwiftUI views read. `PreviewPaneViewController` writes it.
@Observable
final class PreviewPaneState {
    var target: PreviewTarget = .none
    /// "N items" of a folder target (live while the card is up); `nil` = not read yet or not readable.
    var itemCount: Int?
    /// The user's wish (⇧⌘P), remembered across launches. The pane can still be away (see `PreviewPaneRules`).
    var userWants: Bool
    /// ⇧⌘P asked for the pane beside a terminal (TM1): for this tab, while it has one; never saved.
    var besideTerminal = false
    /// The size line of a selection of several (`PreviewSelectionSize`): summed off the main thread for a big one, `nil` until then
    /// (the line shows just the count meanwhile, like the status bar).
    var multipleSize: PreviewSelectionSize?
    /// The window has no room for the pane right now (it stepped aside; not the user's act).
    var noRoom = false
    /// The renderer's controller while a renderer claims the target; `nil` = the pane's own info card (large icon).
    var content: NSViewController?
    /// Changes when `content` is a different controller (SwiftUI re-creates its host then).
    var contentKey = ""
    var renderer: PreviewRendering? { content as? PreviewRendering }

    init(userWants: Bool) { self.userWants = userWants }
}

/// One line of the information list.
struct PreviewRow: Identifiable {
    let label: String
    let value: PreviewInfoRowContribution.Value
    var id: String { label }
    var text: String {
        switch value {
        case .text(let text): return text
        case .folder(let url): return url.path
        case .tags(let tags): return tags.map(\.name).joined(separator: ", ")
        }
    }
}

extension PreviewPaneState {
    /// The name and the line under it. Reads the target and the folder's count, so a SwiftUI body (or the driver) sees them live.
    var heading: (title: String, subtitle: String)? {
        switch target {
        case .none:
            return nil
        case .folder(let entry), .single(let entry):
            let title = entry.url.isFilesystemRoot ? PathUtil.folderTitle(entry.url) : entry.name
            let subtitle = PreviewText.subtitle(
                kind: entry.kind, isFolder: entry.isDirectory, isPackage: entry.isPackage, size: entry.size,
                itemCount: entry.isDirectory ? itemCount : nil)
            return (title, subtitle)
        case .multiple(let entries):
            // never a pass over the selection here: a body runs on the main thread, and ⌘A in a folder of 100,000 files is a big one
            guard let size = multipleSize else { return (PreviewText.itemsLabel(entries.count), "") }
            return PreviewText.multiple(count: entries.count, filesSize: size.filesSize, hasFolders: size.hasFolders)
        }
    }

    /// The information rows of the shown entry: every contribution's row for it, same labels collapsed (`InfoRowMerge`).
    /// Evaluated by the caller's body, so what a row's closure reads (an `@Observable` folder size, say) keeps it current.
    func rows(in registry: AppRegistry) -> [PreviewRow] {
        guard let entry = target.entry else { return [] }
        let candidates = registry.previewInfoRows.items.map {
            InfoRowCandidate(label: $0.label, order: $0.order, priority: $0.priority, value: $0.value(entry))
        }
        return InfoRowMerge.merge(candidates).map { PreviewRow(label: $0.label, value: $0.value) }
    }
}

extension AppRegistry {
    /// The preview actions that apply to the selection `ctx` names.
    func applicablePreviewActions(_ ctx: CommandContext) -> [PreviewActionContribution] {
        previewActions.items.filter { $0.when?(ctx) ?? true }
    }
}
