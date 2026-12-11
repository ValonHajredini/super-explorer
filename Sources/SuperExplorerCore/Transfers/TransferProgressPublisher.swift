import Foundation

/// Tells the system about a transfer: an `NSProgress` of the file kind with the file-operation kind (copying / duplicating) and the
/// destination as its `fileURL`, **published** — so what watches progress by file URL (Finder, the Dock, any app that subscribes with
/// `Progress.addSubscriber(forFileURL:)`) can show it and, because it is cancellable, stop it: Cancel pressed over there reaches
/// `onCancel`, the same as the Cancel button of the transfers popover.
///
/// The `fileURL` is the destination *folder*: the items are written under hidden working names and take their final names when each one
/// is complete (so nothing half-written ever shows), which means there is no item to point at while they are being copied.
public final class TransferProgressPublisher: Sendable {
    /// The published object (what a subscriber sees a proxy of).
    public let progress: Progress

    public init(kind: TransferKind, destination: URL, onCancel: @escaping @Sendable () -> Void) {
        let progress = Progress(totalUnitCount: -1)  // indeterminate until the pre-walk knows
        progress.kind = .file
        progress.setUserInfoObject(kind == .duplicate ? Progress.FileOperationKind.duplicating : .copying, forKey: .fileOperationKindKey)
        progress.setUserInfoObject(destination, forKey: .fileURLKey)
        progress.isCancellable = true
        progress.isPausable = false
        progress.cancellationHandler = onCancel
        self.progress = progress
    }

    /// Make it visible to the system.
    public func publish() { progress.publish() }

    /// Bring it up to date with the transfer's counters.
    public func update(_ s: TransferTracker.Snapshot, bytesPerSecond: Double? = nil, secondsLeft: Double? = nil) {
        progress.totalUnitCount = s.bytesTotal ?? -1
        progress.completedUnitCount = s.bytesDone
        progress.setUserInfoObject(s.filesDone, forKey: .fileCompletedCountKey)
        if let files = s.filesTotal { progress.setUserInfoObject(files, forKey: .fileTotalCountKey) }
        if let bytesPerSecond, bytesPerSecond > 0 { progress.setUserInfoObject(bytesPerSecond, forKey: .throughputKey) }
        if let secondsLeft { progress.setUserInfoObject(secondsLeft, forKey: .estimatedTimeRemainingKey) }
    }

    /// The transfer is over: take it down.
    public func unpublish() { progress.unpublish() }
}
