import Foundation
import Synchronization
import Testing

@testable import SuperExplorerCore

@Suite("Transfers — the NSProgress the system sees")
struct TransferProgressPublisherTests {
    /// What a subscriber (Finder, the Dock, any app) is told about files under `folder`.
    private final class Watcher: Sendable {
        let published = Synchronization.Mutex<[Progress]>([])
        let unpublished = Synchronization.Mutex(0)
    }

    @Test func aPublishedTransferIsSeenBySubscribersByItsDestinationAndCancelReachesUs() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("se-core-progress-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let watcher = Watcher()
        let token = Progress.addSubscriber(forFileURL: folder) { progress in
            watcher.published.withLock { $0.append(progress) }
            return { watcher.unpublished.withLock { $0 += 1 } }
        }
        defer { Progress.removeSubscriber(token) }

        let cancelled = Synchronization.Mutex(false)
        let publisher = TransferProgressPublisher(kind: .copy, destination: folder) { cancelled.withLock { $0 = true } }
        publisher.publish()
        try await poll { !watcher.published.withLock { $0 }.isEmpty }

        let seen = try #require(watcher.published.withLock { $0.first })
        #expect(seen.kind == .file, "the file kind")
        #expect((seen.userInfo[.fileOperationKindKey] as? Progress.FileOperationKind) == .copying, "…and what is done to the file")
        #expect(seen.isCancellable)

        var snapshot = TransferTracker.Snapshot()
        snapshot.bytesTotal = 1000
        snapshot.bytesDone = 250
        publisher.update(snapshot)
        #expect(publisher.progress.totalUnitCount == 1000 && publisher.progress.completedUnitCount == 250)
        snapshot.bytesTotal = nil
        publisher.update(snapshot)
        #expect(publisher.progress.totalUnitCount == -1, "no total: indeterminate")

        seen.cancel()  // Finder's cancel
        try await poll { cancelled.withLock { $0 } }
        publisher.unpublish()
        try await poll { watcher.unpublished.withLock { $0 } == 1 }
    }

    @Test func aDuplicateIsPublishedAsADuplicate() {
        let publisher = TransferProgressPublisher(kind: .duplicate, destination: URL(fileURLWithPath: "/tmp")) {}
        #expect((publisher.progress.userInfo[.fileOperationKindKey] as? Progress.FileOperationKind) == .duplicating)
        #expect((publisher.progress.userInfo[.fileURLKey] as? URL) == URL(fileURLWithPath: "/tmp"))
    }

    private func poll(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !condition() {
            if Date() > deadline { Issue.record("timed out"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
