import Foundation
import Observation
import SuperExplorerCore

/// How many pages the PDFs the preview has opened have, for the "Pages" row under the preview. The renderer records the count when its
/// document is open (a locked PDF once it is unlocked); the row reads it inside a SwiftUI body, so it appears when the count arrives.
@Observable
final class PDFPageCounts {
    static let shared = PDFPageCounts()

    private struct Key: Hashable {
        let url: URL
        let modified: Date?
    }
    private var counts: [Key: Int] = [:]
    @ObservationIgnored private var order: [Key] = []

    func count(for entry: FileEntry) -> Int? { counts[Key(url: entry.url, modified: entry.modified)] }

    func record(_ count: Int, for entry: FileEntry) {
        let key = Key(url: entry.url, modified: entry.modified)
        if counts[key] == nil { order.append(key) }
        counts[key] = count
        if order.count > 100 { counts[order.removeFirst()] = nil }
    }
}
