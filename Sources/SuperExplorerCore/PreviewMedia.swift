import Foundation
import UniformTypeIdentifiers

// The pure rules of the video / audio preview (P6): which files are media, what AVFoundation said about one, the words of
// the info rows and of the failure messages, the poster frame's time and "sound on hover". Everything that needs AVKit lives
// in `Features/PreviewMedia`; this file has no framework beyond Foundation, so `PreviewMediaTests` runs without an app.

/// What the preview shows a file as. A video that turns out to have no picture (a `.mov` holding only sound) is shown as audio
/// once the file has been read; this is the guess made from the name and type, before that.
public enum PreviewMediaKind: String, Sendable, Equatable {
    case video, audio
}

public enum PreviewMediaKinds {
    /// Used when the system gave no type (an entry made by hand); a listing always carries one. The system types decide first.
    public static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "qt", "mkv", "webm", "avi", "mpg", "mpeg", "mpe", "m2v", "mts", "m2ts", "3gp", "3g2", "flv", "wmv", "ogv",
    ]
    public static let audioExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "m4r", "aac", "wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "ogg", "oga", "opus", "amr", "ac3", "mid",
        "midi", "wma", "au", "snd",
    ]
    /// `.ts` is a TypeScript file far more often than an MPEG-2 transport stream (and AVFoundation does not play those anyway):
    /// the text preview keeps it, whatever type the system guessed.
    public static let notMediaExtensions: Set<String> = ["ts", "tsx"]
    /// `.mts` is both a camcorder's AVCHD clip and a TypeScript module. The size tells them apart: a second of AVCHD is over a
    /// megabyte, a source file is far under one.
    public static let smallestCamcorderClip: Int64 = 1_000_000

    /// `nil` = not something this preview plays.
    public static func kind(contentType: String?, ext: String, size: Int64? = nil) -> PreviewMediaKind? {
        let ext = ext.lowercased()
        if notMediaExtensions.contains(ext) { return nil }
        if ext == "mts", let size, size < smallestCamcorderClip { return nil }
        if let id = contentType, let type = UTType(id) {
            // a playlist (`.m3u`) is text about media, not media
            if type.conforms(to: .playlist) { return nil }
            if type.conforms(to: .audio) { return .audio }
            if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        }
        if audioExtensions.contains(ext) { return .audio }
        if videoExtensions.contains(ext) { return .video }
        return nil
    }
}

/// Whether AVFoundation can play what a file holds.
public enum MediaOutcome: String, Sendable, Equatable {
    case playable
    /// FairPlay or another protected stream: it can be read but not played here.
    case protected
    /// Broken, truncated, an unsupported format or codec, or no tracks.
    case unplayable
}

/// What the probe of a file found: the facts the info rows, the card and the player are made from. A value, so the rows can
/// be built and tested without a player.
public struct MediaFacts: Sendable, Equatable {
    public var outcome: MediaOutcome
    /// A video track: the picture decides whether the pane shows the player or the audio card.
    public var hasVideo: Bool
    /// Seconds; `nil` for a stream of unknown length.
    public var duration: Double?
    /// The size as it is shown (a clip shot upright is not 1080 × 1920 turned on its side).
    public var width: Int?
    public var height: Int?
    public var frameRate: Double?
    /// Codec names in track order, no repeats: `["H.264", "AAC"]`.
    public var codecs: [String]
    public var title: String?
    public var artist: String?
    public var album: String?

    public init(
        outcome: MediaOutcome, hasVideo: Bool = false, duration: Double? = nil, width: Int? = nil, height: Int? = nil,
        frameRate: Double? = nil, codecs: [String] = [], title: String? = nil, artist: String? = nil, album: String? = nil
    ) {
        self.outcome = outcome
        self.hasVideo = hasVideo
        self.duration = duration
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.codecs = codecs
        self.title = title
        self.artist = artist
        self.album = album
    }

    /// The facts of a file that could not be read at all.
    public static let unplayable = MediaFacts(outcome: .unplayable)
}

public enum PreviewMediaRules {
    /// The one outcome of what `AVAsset` answered: protected content wins (it says why), then "playable with something to play".
    public static func outcome(isPlayable: Bool, hasProtectedContent: Bool, hasPlayableTracks: Bool) -> MediaOutcome {
        if hasProtectedContent { return .protected }
        return isPlayable && hasPlayableTracks ? .playable : .unplayable
    }

    /// The plain words shown instead of a player; `nil` for a file that plays.
    public static func message(for outcome: MediaOutcome, kind: PreviewMediaKind) -> String? {
        switch (outcome, kind) {
        case (.playable, _): return nil
        case (.unplayable, .video): return String(localized: "This video can’t be played. It may be damaged or in a format macOS does not support.")
        case (.unplayable, .audio): return String(localized: "This audio can’t be played. It may be damaged or in a format macOS does not support.")
        case (.protected, .video): return String(localized: "This video is copy-protected (DRM) and can’t be played here.")
        case (.protected, .audio): return String(localized: "This audio is copy-protected (DRM) and can’t be played here.")
        }
    }

    /// The moment the poster frame is taken: a tenth of the way in (a clip's first frame is often black), at most one second in.
    /// Nothing is known about the length → the very first frame.
    public static func posterTime(duration: Double?) -> Double {
        guard let duration, duration.isFinite, duration > 0 else { return 0 }
        return min(duration * 0.1, 1)
    }

    /// The size of the poster as decoded, in points: more than the pane will ever show (300 pt wide, 640 at most, 2× screens).
    public static let posterMaxPoints = 640.0

    /// The pixel size an embedded cover is shrunk to (the card shows 128 pt; 2× plus a little).
    public static let artworkMaxPixels = 400

    /// Does the player's sound reach the speakers? Off by default ("Sound on hover" is opt-in): then it is the user's own
    /// volume and mute button that decide. On: a video is silent until the pointer is over it. `silenced` is the test mode,
    /// which never makes a sound whatever the user chose.
    public static func isMuted(soundOnHover: Bool, hovering: Bool, silenced: Bool) -> Bool {
        silenced || (soundOnHover && !hovering)
    }

    /// The title of an audio file's card: the tag when there is one, else nothing (the pane's own heading already names the file).
    public static func clean(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

public enum PreviewMediaFormat {
    /// "2:34", "0:02", "1:02:03" — whole seconds, rounded to the nearest (a 1.97 s clip is "0:02").
    public static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "1920 × 1080".
    public static func dimensions(width: Int, height: Int) -> String { ImageZoom.dimensions(width: width, height: height) }

    /// "60 fps", "29.97 fps": a whole number as it is, else two decimals without trailing zeros.
    public static func frameRate(_ fps: Double) -> String {
        let rounded = (fps * 100).rounded() / 100
        let text = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%g", rounded)
        return String(localized: "\(text) fps")
    }

    /// A track's natural size turned by its preferred transform (a phone clip is stored 1920 × 1080 and turned a quarter):
    /// the size the picture is shown at.
    public static func displaySize(natural: (width: Double, height: Double), transform: (a: Double, b: Double, c: Double, d: Double))
        -> (width: Int, height: Int)
    {
        let w = abs(transform.a * natural.width + transform.c * natural.height)
        let h = abs(transform.b * natural.width + transform.d * natural.height)
        return (Int(w.rounded()), Int(h.rounded()))
    }

    /// Codec names of a track's four-character format code ("avc1" → "H.264"); an unknown code is shown as it is, upper-case.
    public static func codecName(fourCC: String) -> String {
        switch fourCC {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC"
        case "av01": return "AV1"
        case "vp09": return "VP9"
        case "mp4v": return "MPEG-4"
        case "mp1v", "mp2v", "mpg2", "m2v1": return "MPEG-2"
        case "apcn", "apch", "apcs", "apco", "ap4h", "ap4x": return "ProRes"
        case "jpeg", "mjpa", "mjpb": return "Motion JPEG"
        case "h263", "s263": return "H.263"
        case "dvc ", "dvcp", "dvpp", "dv5n", "dv5p": return "DV"
        case "aac ", "mp4a", "aacl": return "AAC"
        case "aach", "aacp": return "HE-AAC"
        case "lpcm", "sowt", "twos", "in24", "in32", "fl32", "fl64", "raw ": return "PCM"
        case ".mp3", "mp3 ": return "MP3"
        case ".mp2": return "MP2"
        case "alac": return "Apple Lossless"
        case "flac": return "FLAC"
        case "ac-3": return "AC-3"
        case "ec-3": return "E-AC-3"
        case "opus": return "Opus"
        case "samr", "sawb": return "AMR"
        case "ulaw": return "µ-law"
        case "alaw": return "A-law"
        case "ima4": return "IMA 4:1"
        default: return fourCC.trimmingCharacters(in: .whitespaces).uppercased()
        }
    }

    /// "H.264, AAC" (no repeats, track order); `nil` when there are none.
    public static func codecs(_ names: [String]) -> String? {
        var seen = Set<String>()
        let unique = names.filter { !$0.isEmpty && seen.insert($0).inserted }
        return unique.isEmpty ? nil : unique.joined(separator: ", ")
    }
}

/// What the preview remembers about media (settings namespace `preview-media`).
public struct PreviewMediaSettings: Codable, Equatable, Sendable {
    public static let namespace = "preview-media"
    /// "Sound on hover" (Hap's E4.5): a video in the pane is silent until the pointer is over it. Off unless the user turns it on.
    public var soundOnHover: Bool

    public init(soundOnHover: Bool = false) { self.soundOnHover = soundOnHover }

    // a missing key is the default, so a file written by an older build still reads
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        soundOnHover = try container.decodeIfPresent(Bool.self, forKey: .soundOnHover) ?? false
    }
}
