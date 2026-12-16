import AppKit
import Observation
import SuperExplorerCore

/// The Finder tags of files, read lazily off the main thread for the "Tags" row. `@Observable`, so a SwiftUI body that asks for tags
/// it does not have yet is re-run when they arrive. The tag story (T1) registers its own, richer "Tags" row with a higher priority.
@Observable
final class TagReader {
    static let shared = TagReader()

    private struct Key: Hashable {
        let url: URL
        let modified: Date?
    }
    private var tags: [Key: [String]] = [:]
    @ObservationIgnored private var requested: Set<Key> = []
    @ObservationIgnored private var order: [Key] = []

    /// The entry's tags (`[]` = untagged); `nil` while they are being read.
    func tags(for entry: FileEntry) -> [PreviewTagDot]? {
        let key = Key(url: entry.url, modified: entry.modified)
        if let known = tags[key] { return known.map { PreviewTagDot(name: $0, color: Self.color(ofTag: $0)) } }
        if requested.insert(key).inserted {
            order.append(key)
            Task { [weak self] in
                let names = await Self.read(key.url)
                self?.store(names, for: key)
            }
        }
        return nil
    }

    private func store(_ names: [String], for key: Key) {
        tags[key] = names
        if order.count > 300, let oldest = order.first {
            order.removeFirst()
            tags[oldest] = nil
            requested.remove(oldest)
        }
    }

    @concurrent private static func read(_ url: URL) async -> [String] {
        guard TagStorage.systemMayRead(url) else { return [] }
        return (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
    }

    /// The seven standard tags have system colours; a tag of your own has none (shown grey).
    static func color(ofTag name: String) -> NSColor? {
        let labels = NSWorkspace.shared.fileLabels
        let colors = NSWorkspace.shared.fileLabelColors
        guard let index = labels.firstIndex(of: name), colors.indices.contains(index) else { return nil }
        return colors[index]
    }
}
