import Foundation
import Observation
import SuperExplorerCore

/// The probes of the files the pane has shown, shared by the player (which needs the verdict and the cover) and the info rows
/// (Duration, Dimensions…, which are evaluated inside the pane's SwiftUI body and need to be told when the answer arrives).
/// `@Observable`, so a body that asked for a file that is still being read is run again when it is in. Only the renderer
/// starts a probe, and it cancels it when the selection moves on, so a file the user only passed by costs a cancelled request.
/// Two windows may show the same file: a probe is cancelled when the last renderer that asked for it has gone.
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
    /// How many renderers wait for the probe of a file that is being read.
    @ObservationIgnored private var waiting: [Key: Int] = [:]
    /// What is kept: a result is a few strings and, for audio, a cover of at most 400 × 400 pixels.
    private static let limit = 40

    /// The probe of `entry`, `nil` while it is being read (or nobody asked yet).
    func result(for entry: FileEntry) -> MediaProbe.Probed? { results[Key(entry)] }

    /// Start reading `entry` unless it is read or being read. Every `load` is answered by one `cancel` when its renderer goes.
    func load(_ entry: FileEntry) {
        let key = Key(entry)
        guard results[key] == nil else { return }
        waiting[key, default: 0] += 1
        guard tasks[key] == nil else { return }
        let url = entry.url
        tasks[key] = Task { [weak self] in
            let result = await MediaProbe.probe(url)
            guard !Task.isCancelled, let self, let result else { return }
            tasks[key] = nil
            waiting[key] = nil
            results[key] = result
            order.append(key)
            if order.count > Self.limit { results[order.removeFirst()] = nil }
        }
    }

    /// A renderer that asked for `entry` has gone (the selection moved on): stop reading unless another one still waits.
    func cancel(_ entry: FileEntry) {
        let key = Key(entry)
        guard let count = waiting[key] else { return }  // already read
        if count > 1 {
            waiting[key] = count - 1
            return
        }
        waiting[key] = nil
        tasks[key]?.cancel()
        tasks[key] = nil
    }

    /// How many files are being read right now (for the driver).
    var loading: Int { tasks.count }
}
