import Foundation
import Observation
import SuperExplorerCore

/// The probes of the files the pane has shown, shared by the player (which needs the verdict and the cover) and the info rows
/// (Duration, Dimensions…, which are evaluated inside the pane's SwiftUI body and need to be told when the answer arrives).
/// `@Observable`, so a body that asked for a file that is still being read is run again when it is in. Only the renderer
/// starts a probe, and it cancels it when the selection moves on, so a file the user only passed by costs a cancelled request.
@Observable
final class MediaFactsStore {
    static let shared = MediaFactsStore()

    private struct Key: Hashable {
        let url: URL
        let modified: Date?
        let size: Int64?
        init(_ entry: FileEntry) {
            url = entry.url
            modified = entry.modified
            size = entry.size
        }
    }

    private var results: [Key: MediaProbe.Probed] = [:]
    @ObservationIgnored private var tasks: [Key: Task<Void, Never>] = [:]
    @ObservationIgnored private var order: [Key] = []
    /// What is kept: a result is a few strings and, for audio, a cover of at most 400 × 400 pixels.
    private static let limit = 40

    /// The probe of `entry`, `nil` while it is being read (or nobody asked yet).
    func result(for entry: FileEntry) -> MediaProbe.Probed? { results[Key(entry)] }

    /// Start reading `entry` unless it is read or being read.
    func load(_ entry: FileEntry) {
        let key = Key(entry)
        guard results[key] == nil, tasks[key] == nil else { return }
        let url = entry.url
        tasks[key] = Task { [weak self] in
            let result = await MediaProbe.probe(url)
            guard !Task.isCancelled, let self else { return }
            tasks[key] = nil
            results[key] = result
            order.append(key)
            if order.count > Self.limit { results[order.removeFirst()] = nil }
        }
    }

    /// The selection moved on before the answer came: stop reading.
    func cancel(_ entry: FileEntry) {
        let key = Key(entry)
        tasks[key]?.cancel()
        tasks[key] = nil
    }

    /// How many files are being read right now (for the driver).
    var loading: Int { tasks.count }
}
