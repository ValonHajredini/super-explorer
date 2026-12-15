import AVFoundation
import AppKit
import ImageIO
import SuperExplorerCore
import Synchronization

/// How the probes went (for the driver): every request ends as `probed` or `cancelled`.
struct MediaProbeStats: Sendable {
    var requests = 0
    var probed = 0
    var cancelled = 0
    var inFlight = 0
    var peakInFlight = 0
}

/// What a file's header says, read through AVFoundation off the main thread. `AVURLAsset` reads a file by ranges — the movie's
/// index (`moov`) and the few bytes it points at — so a 2 GB movie costs what a 2 MB one does; nothing here ever reads the
/// media data itself.
nonisolated enum MediaProbe {
    /// What the probe found: the facts (a pure value, see `MediaFacts`) and the cover art of an audio file, already shrunk.
    /// `CGImage` is immutable, which is what makes handing it across is safe.
    struct Probed: @unchecked Sendable {
        var facts: MediaFacts
        var artwork: CGImage?
    }

    /// The **only** place an `AVURLAsset` is made (`H1_MediaAssetTests` fails for any other): the probe, the poster, the
    /// player, the viewer and Get Info. A movie can point at media that lives somewhere else; a reference to the network is
    /// not followed, so looking at a file never goes online. Said explicitly: an asset made without the option reports that
    /// it follows everything (`referenceRestrictions == 0`, macOS 27), whatever the SDK header calls the default.
    static func asset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidLocalReferenceToRemote.rawValue])
    }

    /// At most this many files are read at once, the newest request first (`LIFOGate`, like the image renderer's decodes): holding ↓
    /// through a folder of movies leaves the ones stepped past in the queue — their renderer is released, its task cancelled, and
    /// a cancelled request leaves the queue without opening its file. The poster frame waits for a slot of the same gate.
    static let maxConcurrent = 2
    private static let gate = LIFOGate(limit: maxConcurrent)
    private static let statistics = Mutex(MediaProbeStats())
    static var stats: MediaProbeStats { statistics.withLock { $0 } }

    /// e2e only (`SE_E2E=1` + `SE_PREVIEW_DELAY_MS`, the image renderer's variable): every probe waits this long (cancellably) once
    /// it has its slot, so a test can step on faster than files are read and watch the stepped-past ones be cancelled.
    private static let e2eDelayMilliseconds: Int = {
        let env = ProcessInfo.processInfo.environment
        guard env["SE_E2E"] == "1" else { return 0 }
        return env["SE_PREVIEW_DELAY_MS"].flatMap { Int($0) }.map { max(0, $0) } ?? 0
    }()

    /// What the file holds, bounded and cancellable. `nil` = the calling task was cancelled (the selection moved on); a file
    /// AVFoundation cannot open is `MediaFacts.unplayable`, never an error.
    @concurrent
    static func probe(_ url: URL) async -> Probed? {
        statistics.withLock { $0.requests += 1 }
        do { try await gate.acquire() } catch {
            statistics.withLock { $0.cancelled += 1 }
            return nil
        }
        statistics.withLock {
            $0.inFlight += 1
            $0.peakInFlight = max($0.peakInFlight, $0.inFlight)
        }
        if e2eDelayMilliseconds > 0 { try? await Task.sleep(for: .milliseconds(e2eDelayMilliseconds)) }
        let result: Probed? = Task.isCancelled ? nil : await read(url)
        await gate.release()
        let cancelled = result == nil || Task.isCancelled
        statistics.withLock {
            $0.inFlight -= 1
            if cancelled { $0.cancelled += 1 } else { $0.probed += 1 }
        }
        return cancelled ? nil : result
    }

    private static func read(_ url: URL) async -> Probed {
        let asset = asset(url)
        do {
            let (playable, protected, duration) = try await asset.load(.isPlayable, .hasProtectedContent, .duration)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            try Task.checkCancellation()

            var facts = MediaFacts(
                outcome: PreviewMediaRules.outcome(
                    isPlayable: playable, hasProtectedContent: protected, hasPlayableTracks: !videoTracks.isEmpty || !audioTracks.isEmpty),
                hasVideo: !videoTracks.isEmpty)
            if duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0 { facts.duration = duration.seconds }

            var codecs: [String] = []
            if let video = videoTracks.first {
                let (natural, transform, rate, descriptions) = try await video.load(
                    .naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions)
                let size = PreviewMediaFormat.displaySize(
                    natural: (natural.width, natural.height),
                    transform: (transform.a, transform.b, transform.c, transform.d))
                if size.width > 0, size.height > 0 { (facts.width, facts.height) = (size.width, size.height) }
                if rate > 0 { facts.frameRate = Double(rate) }
                codecs += descriptions.map { codecName(of: $0) }
            }
            for track in audioTracks.prefix(1) {
                let descriptions = try await track.load(.formatDescriptions)
                codecs += descriptions.map { codecName(of: $0) }
            }
            facts.codecs = codecs.filter { !$0.isEmpty }

            // tags and cover art: the common keys cover ID3, iTunes (M4A) and the QuickTime / AIFF ones alike
            var artwork: CGImage?
            if facts.outcome == .playable {
                let items = (try? await asset.load(.commonMetadata)) ?? []
                facts.title = PreviewMediaRules.clean(await string(items, .commonIdentifierTitle))
                facts.artist = PreviewMediaRules.clean(await string(items, .commonIdentifierArtist))
                facts.album = PreviewMediaRules.clean(await string(items, .commonIdentifierAlbumName))
                if !facts.hasVideo { artwork = await cover(items) }
            }
            return Probed(facts: facts, artwork: artwork)
        } catch {
            return Probed(facts: .unplayable, artwork: nil)
        }
    }

    private static func codecName(of description: CMFormatDescription) -> String {
        let code = CMFormatDescriptionGetMediaSubType(description)
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF), UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        return PreviewMediaFormat.codecName(fourCC: String(decoding: bytes, as: UTF8.self))
    }

    private static func string(_ items: [AVMetadataItem], _ identifier: AVMetadataIdentifier) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first else { return nil }
        return try? await item.load(.stringValue)
    }

    /// The embedded picture, decoded no larger than the card needs. An embedded picture is part of the file's header, but a hostile
    /// one can be huge: anything over 32 MB is left alone.
    private static func cover(_ items: [AVMetadataItem]) async -> CGImage? {
        guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first,
            let data = try? await item.load(.dataValue), data.count > 0, data.count < 32 * 1024 * 1024,
            let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: PreviewMediaRules.artworkMaxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The poster frame: the picture at `seconds`, or the nearest frame the file has an index entry for (fast: no decoding
    /// from the previous keyframe). `nil` when there is no picture to make.
    @concurrent
    static func poster(of url: URL, at seconds: Double, maxPoints: Double) async -> PosterFrame? {
        do { try await gate.acquire() } catch { return nil }
        let frame = await posterFrame(of: url, at: seconds, maxPoints: maxPoints)
        await gate.release()
        return frame
    }

    private static func posterFrame(of url: URL, at seconds: Double, maxPoints: Double) async -> PosterFrame? {
        let generator = AVAssetImageGenerator(asset: asset(url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPoints * 2, height: maxPoints * 2)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        for time in seconds > 0 ? [seconds, 0] : [0] {
            if Task.isCancelled { return nil }
            if let (image, _) = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)) {
                return PosterFrame(image: image)
            }
        }
        return nil
    }

    struct PosterFrame: @unchecked Sendable {  // an immutable CGImage
        let image: CGImage
    }
}
