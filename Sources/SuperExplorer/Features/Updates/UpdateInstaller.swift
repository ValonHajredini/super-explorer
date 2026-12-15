import CryptoKit
import Foundation
import SuperExplorerCore

/// The slow half of an update, all off the main thread (X19): download the disk image and check its checksum; open it, copy the app next
/// to the running one under a hidden name, and check THE COPY (never the image: nothing can change between the check and the use).
nonisolated enum UpdateInstaller {
    // MARK: download

    /// Download `asset` into `folder` (every older download there is removed first). `progress` hears 0...1 as bytes arrive.
    @concurrent
    static func download(
        _ asset: UpdateRelease.Asset, into folder: URL, isE2E: Bool, version: String, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        guard UpdateAddress.isAcceptable(asset.url, isE2E: isE2E) else { throw UpdateFailure.insecureAddress }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for old in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: old) }

        var request = URLRequest(url: asset.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("SuperExplorer/\(version)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let reporter = ProgressReporter(progress, isE2E: isE2E)
        let temporary: URL, response: URLResponse
        do {
            (temporary, response) = try await session.download(for: request, delegate: reporter)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw UpdateFailure.downloadFailed((error as NSError).localizedDescription)
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? fm.removeItem(at: temporary)
            throw UpdateFailure.downloadFailed("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        let name = (asset.name as NSString).lastPathComponent
        let image = folder.appendingPathComponent(name.isEmpty ? "Super-Explorer.dmg" : name)
        do { try fm.moveItem(at: temporary, to: image) } catch { throw UpdateFailure.downloadFailed(error.localizedDescription) }
        if let expected = asset.sha256, sha256(of: image) != expected {
            try? fm.removeItem(at: image)
            throw UpdateFailure.checksumMismatch
        }
        progress(1)
        return image
    }

    /// Hears the task begin and polls its `Progress` (the async download API reports bytes no other way).
    private final class ProgressReporter: NSObject, URLSessionTaskDelegate {
        private let report: @Sendable (Double) -> Void
        private let isE2E: Bool
        init(_ report: @escaping @Sendable (Double) -> Void, isE2E: Bool) {
            self.report = report
            self.isE2E = isE2E
        }

        /// GitHub redirects the download to its storage: a redirect to anything but a secure address is not followed.
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(request.url.map { UpdateAddress.isAcceptable($0, isE2E: isE2E) } == true ? request : nil)
        }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            let progress = task.progress
            let report = report
            Task.detached {
                while !Task.isCancelled, task.state == .running || task.state == .suspended {
                    report(progress.fractionCompleted)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }
    }

    /// The SHA-256 of a file as lower-case hex, read in chunks (a disk image is megabytes).
    static func sha256(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: stage

    struct Running: Sendable {
        var bundle: URL
        var identity: UpdateIdentity.Running
        var isE2E: Bool
        var isDistribution: Bool
    }

    /// Open the image, copy its one app next to the running app under a hidden name, let the image go, and check the copy. Anything
    /// wrong: the copy is removed and the reason thrown — nothing else was touched.
    @concurrent
    static func stage(image: URL, release: UpdateRelease, running: Running, scratch: URL) async throws -> URL {
        guard DiskImage.canAttachQuietly(image) else { throw UpdateFailure.imageUnreadable }
        let mounts = scratch.appendingPathComponent("mount-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let volumes = DiskImage.attach(image, under: mounts)
        defer {
            DiskImage.detach(volumes)
            try? FileManager.default.removeItem(at: mounts)
        }
        guard !volumes.isEmpty else { throw UpdateFailure.imageUnreadable }
        guard case .install(let app) = DiskImage.plan(roots: volumes) else { throw UpdateFailure.noSingleApp }

        let staged = running.bundle.deletingLastPathComponent().appendingPathComponent(UpdateStaging.name(pid: ProcessInfo.processInfo.processIdentifier))
        try? FileManager.default.removeItem(at: staged)
        let copy = BoundedProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/ditto"), arguments: [app.path, staged.path], timeout: 300)
        guard copy.succeeded else {
            try? FileManager.default.removeItem(at: staged)
            throw UpdateFailure.stagingFailed(copy.timedOut ? String(localized: "It took too long.") : copy.standardError)
        }
        DiskImage.detach(volumes)

        let refusal = verify(staged, release: release, running: running)
        if let refusal {
            try? FileManager.default.removeItem(at: staged)
            throw refusal
        }
        return staged
    }

    /// The staged copy's identity and, in an installed build, Gatekeeper's word. `nil` = fine.
    static func verify(_ staged: URL, release: UpdateRelease, running: Running) -> UpdateFailure? {
        let candidate = UpdateCodeCheck.candidate(at: staged, requirementTeam: running.identity.teamID)
        if let refusal = UpdateIdentity.refusal(candidate: candidate, running: running.identity, release: release.version, allowAdHoc: running.isE2E) {
            return refusal
        }
        // an installed build also asks the system whether it would run the app (notarization included)
        if running.isDistribution, running.identity.teamID != nil {
            let assessed = BoundedProcess.run(
                executable: URL(fileURLWithPath: "/usr/sbin/spctl"), arguments: ["--assess", "--type", "execute", staged.path], timeout: 90)
            if !assessed.succeeded { return .gatekeeperRejected }
        }
        return nil
    }
}
