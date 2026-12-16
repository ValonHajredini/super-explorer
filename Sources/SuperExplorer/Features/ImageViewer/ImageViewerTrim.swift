import AVFoundation
import AVKit
import AppKit
import SuperExplorerCore

/// What a trim is doing (the window controller keeps one).
struct TrimState {
    enum Phase: String { case idle, trimming, done, failed, cancelled }
    var phase = Phase.idle
    var progress = 0.0
    var range: (start: Double, end: Double)?
    /// Where the last finished copy landed.
    var copy: String?
    var message = ""
    var finished = 0
    var task: Task<Void, Never>?
}

/// **Trim ⌘T on a video (X18).** The system player's own trim bar (`AVPlayerView.beginTrimming`); "Trim" there exports the chosen part as
/// a **copy** next to the original — "clip (trimmed).mov", the first name nothing has (`VideoTrim`) — and the original is not touched.
/// The export passes the video through (no re-encoding) when its format allows, runs off the main thread with a progress bar over the
/// picture (and Cancel) when it takes a moment, lands through an exclusive rename (never over anything) and is one step of the undo
/// history (`JournalOp.trim`: ⌘Z sends the copy to the Trash). The copy joins the viewer's sequence like any new file of the folder.
extension ImageViewerWindowController {
    var isTrimming: Bool { trimState.phase == .trimming }

    var canTrim: Bool { isVideo && !isTrimming && content.video.canTrim }

    /// Show the player's trim bar; on "Trim" export what it chose.
    func beginTrim() {
        guard canTrim else { return }
        guard let url = currentURL else { return }
        content.video.beginTrimming { [weak self] chosen in
            guard let self else { return }
            let range = content.video.trimRange
            content.video.resetTrimRange()  // the bar leaves its bounds on the player item; the clip on show stays whole
            guard chosen, currentURL == url else { return }
            let duration = content.video.facts?.duration ?? 0
            guard let range, VideoTrim.isUseful(start: range.start, end: range.end, duration: duration) else {
                tell(String(localized: "Drag the ends of the trim bar to choose the part to keep, then press Trim."))
                return
            }
            exportTrim(of: url, start: range.start, end: range.end)
        }
    }

    /// Export `start…end` (seconds) of `url` as a trimmed copy next to it.
    func exportTrim(of url: URL, start: Double, end: Double) {
        guard !isTrimming else { return }
        trimState.phase = .trimming
        trimState.progress = 0
        trimState.range = (start, end)
        trimState.message = ""
        trimState.copy = nil
        refreshChrome()
        content.video.pause()
        let shownAfter = Task { [weak self] in
            // a clip that is quick to cut leaves no flash of progress
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, isTrimming else { return }
            content.showTrimProgress(String(localized: "Trimming “\(url.lastPathComponent)”…"), fraction: trimState.progress) { [weak self] in
                self?.cancelTrim()
            }
        }
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.trimProgressChanged(fraction) }
        }
        trimState.task = Task { [weak self] in
            let outcome = await ViewerTrimExport.run(url, start: start, end: end, progress: report)
            shownAfter.cancel()
            guard let self else { return }
            content.hideTrimProgress()
            switch outcome {
            case .done(let copy):
                trimState.phase = .done
                trimState.progress = 1
                trimState.copy = copy.path
                trimState.finished += 1
                services.journal.record(.trim, items: [JournalItem(from: url, to: copy)])
                if !isClosed { tell(String(localized: "Saved “\(copy.lastPathComponent)” next to the original.")) }
            case .cancelled:
                trimState.phase = .cancelled
            case .failed(let message):
                trimState.phase = .failed
                trimState.message = message
                if !isClosed { tell(message) }
            }
            refreshChrome()
        }
    }

    fileprivate func trimProgressChanged(_ fraction: Double) {
        guard isTrimming else { return }
        trimState.progress = fraction
        content.updateTrimProgress(fraction)
    }

    /// e2e seam: trim the middle half of the clip on show, as if the trim bar had been dragged to it and "Trim" pressed.
    func exportTrimFromSeam() {
        guard canTrim, let url = currentURL else { return }
        let duration = content.video.facts?.duration ?? 0
        exportTrim(of: url, start: duration * 0.25, end: duration * 0.75)
    }

    func cancelTrim() {
        guard isTrimming else { return }
        trimState.task?.cancel()
    }

    var trimTestState: [String: Any] {
        var state: [String: Any] = [
            "phase": trimState.phase.rawValue, "progress": trimState.progress, "finished": trimState.finished, "message": trimState.message,
            "trimmable": content.video.canTrim,
        ]
        if let range = trimState.range { state["range"] = ["start": range.start, "end": range.end] }
        if let copy = trimState.copy { state["copy"] = copy }
        return state
    }
}

enum TrimOutcome: Sendable {
    case done(URL)
    case cancelled
    case failed(String)
}

/// The export itself: the clip's part into a temporary file on the folder's own volume, then an exclusive rename to the first free name.
enum ViewerTrimExport {
    static func run(_ url: URL, start: Double, end: Double, progress: @escaping @Sendable (Double) -> Void) async -> TrimOutcome {
        let folder = url.parentFolder
        let fm = FileManager.default
        guard let holder = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true) else {
            return .failed(String(localized: "“\(url.lastPathComponent)” couldn’t be trimmed: there is no room to work beside it."))
        }
        defer { try? fm.removeItem(at: holder) }
        let asset = MediaProbe.asset(url)
        let type: AVFileType = switch url.pathExtension.lowercased() {
        case "mp4": .mp4
        case "m4v": .m4v
        default: .mov
        }
        let temp = holder.appendingPathComponent("trimmed.\(url.pathExtension.isEmpty ? "mov" : url.pathExtension)")
        do {
            guard let duration = try? await asset.load(.duration), duration.isNumeric else {
                return .failed(String(localized: "“\(url.lastPathComponent)” couldn’t be trimmed."))
            }
            let timescale = duration.timescale > 0 ? duration.timescale : 600
            let range = CMTimeRange(
                start: CMTime(seconds: max(0, start), preferredTimescale: timescale),
                end: CMTime(seconds: min(duration.seconds, end), preferredTimescale: timescale))
            // the same format when the video can be passed through; otherwise a high-quality re-encode
            let preset = await AVAssetExportSession.compatibility(ofExportPreset: AVAssetExportPresetPassthrough, with: asset, outputFileType: type)
                ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
                return .failed(String(localized: "“\(url.lastPathComponent)” couldn’t be trimmed."))
            }
            session.timeRange = range
            // the session is used by one task at a time (the export) and read for its state by the other: it is handed over, not shared
            nonisolated(unsafe) let box = session
            let watcher = Task {
                for await state in box.states(updateInterval: 0.2) {
                    if case .exporting(let p) = state { progress(p.fractionCompleted) }
                }
            }
            defer { watcher.cancel() }
            try await withTaskCancellationHandler {
                try await box.export(to: temp, as: type)
            } onCancel: {
                box.cancelExport()
            }
            try Task.checkCancellation()
            guard FileManager.default.fileExists(atPath: temp.path) else { return .failed(String(localized: "“\(url.lastPathComponent)” couldn’t be trimmed.")) }
            let placed = try VideoTrim.place(temp, nextTo: url)
            _ = folder
            return .done(placed)
        } catch is CancellationError {
            return .cancelled
        } catch {
            if Task.isCancelled { return .cancelled }
            return .failed(String(localized: "“\(url.lastPathComponent)” couldn’t be trimmed."))
        }
    }
}
