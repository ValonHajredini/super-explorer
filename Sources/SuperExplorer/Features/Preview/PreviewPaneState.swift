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
}

/// The pane's observable state: what the SwiftUI views read. `PreviewPaneViewController` writes it.
@Observable
final class PreviewPaneState {
    var target: PreviewTarget = .none
    /// "N items" of a folder target (live while the card is up); `nil` = not read yet or not readable.
    var itemCount: Int?
    /// The user's wish (⇧⌘P), remembered across launches. The pane can still be away (see `PreviewPaneRules`).
    var userWants: Bool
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
            let files = entries.reduce(Int64(0)) { $0 + ($1.isDirectoryOnDisk ? 0 : ($1.size ?? 0)) }
            return PreviewText.multiple(count: entries.count, filesSize: files, hasFolders: entries.contains { $0.isDirectoryOnDisk })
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
