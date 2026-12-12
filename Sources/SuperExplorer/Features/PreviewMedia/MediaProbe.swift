import AVFoundation
import AppKit
import ImageIO
import SuperExplorerCore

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

    /// The asset of a local file, for the probe, the poster and the player alike. A QuickTime movie can point at media that
    /// lives somewhere else; one that points at the network is not followed (the preview never goes online for a file). That is
    /// AVFoundation's default for a local file — said here so it stays the rule if the default ever moves.
    static func asset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidLocalReferenceToRemote.rawValue])
    }

    /// Never fails: a file AVFoundation cannot open is `MediaFacts.unplayable`.
    @concurrent
    static func probe(_ url: URL) async -> Probed {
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
