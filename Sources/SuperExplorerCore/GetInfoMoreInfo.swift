import Foundation

/// What the file itself (ImageIO, AVFoundation, PDFKit) or Spotlight says about its contents — the facts of Get Info's "More Info"
/// section. A plain value the app fills off the main thread; the words are made here.
public struct GetInfoMetadata: Sendable, Equatable {
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// Pixels per inch, when the picture says (ImageIO).
    public var dpiX: Double?
    public var dpiY: Double?
    /// "RGB", "Gray", "CMYK", "Lab".
    public var colorSpace: String?
    /// "sRGB IEC61966-2.1", "Display P3".
    public var colorProfile: String?
    public var hasAlpha: Bool?
    public var durationSeconds: Double?
    /// "H.264", "AAC" — the codecs of a movie's or sound's tracks.
    public var codecs: [String] = []
    public var pageCount: Int?
    public var title: String?
    public var authors: [String] = []
    /// Spotlight's "date last opened": the General section's Last opened row.
    public var lastOpened: Date?

    public init() {}

    /// Nothing "More Info" would list.
    public var isEmpty: Bool { GetInfoMoreInfo.lines(for: self).isEmpty }
}

/// One row of a section: a title and its value.
public struct GetInfoLine: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let value: String
    public init(id: String, title: String, value: String) {
        self.id = id
        self.title = title
        self.value = value
    }
}

public enum GetInfoMoreInfo {
    /// "More Info" rows, top to bottom: what a picture, a movie or sound, or a document says about itself. A fact the file
    /// does not have is not a row (Finder leaves it out too).
    public static func lines(for metadata: GetInfoMetadata) -> [GetInfoLine] {
        var lines: [GetInfoLine] = []
        if let w = metadata.pixelWidth, let h = metadata.pixelHeight, w > 0, h > 0 {
            lines.append(GetInfoLine(id: "dimensions", title: String(localized: "Dimensions"), value: dimensions(w, h)))
        }
        if let duration = metadata.durationSeconds, duration > 0 {
            lines.append(GetInfoLine(id: "duration", title: String(localized: "Duration"), value: self.duration(duration)))
        }
        if let pages = metadata.pageCount, pages > 0 {
            lines.append(GetInfoLine(id: "pages", title: String(localized: "Pages"), value: pages.formatted(.number)))
        }
        if let dx = metadata.dpiX, let dy = metadata.dpiY, dx > 0, dy > 0 {
            lines.append(GetInfoLine(id: "resolution", title: String(localized: "Resolution"), value: resolution(dx, dy)))
        }
        if let space = metadata.colorSpace, !space.isEmpty {
            lines.append(GetInfoLine(id: "color-space", title: String(localized: "Color space"), value: space))
        }
        if let profile = metadata.colorProfile, !profile.isEmpty {
            lines.append(GetInfoLine(id: "color-profile", title: String(localized: "Color profile"), value: profile))
        }
        if let alpha = metadata.hasAlpha {
            lines.append(GetInfoLine(id: "alpha", title: String(localized: "Alpha channel"), value: alpha ? String(localized: "Yes") : String(localized: "No")))
        }
        if !metadata.codecs.isEmpty {
            lines.append(GetInfoLine(id: "codecs", title: String(localized: "Codecs"), value: metadata.codecs.joined(separator: ", ")))
        }
        if let title = metadata.title, !title.isEmpty {
            lines.append(GetInfoLine(id: "title", title: String(localized: "Title"), value: title))
        }
        if !metadata.authors.isEmpty {
            lines.append(GetInfoLine(id: "authors", title: String(localized: "Authors"), value: metadata.authors.joined(separator: ", ")))
        }
        return lines
    }

    /// "1024 × 768" (pixels are counted without a thousands separator, as Finder writes them).
    public static func dimensions(_ width: Int, _ height: Int) -> String {
        String(localized: "\(width.formatted(.number.grouping(.never))) × \(height.formatted(.number.grouping(.never)))")
    }

    /// "72 dpi" when both directions agree, else "72 × 144 dpi".
    public static func resolution(_ x: Double, _ y: Double) -> String {
        let (rx, ry) = (Int(x.rounded()), Int(y.rounded()))
        return rx == ry ? String(localized: "\(rx) dpi") : String(localized: "\(rx) × \(ry) dpi")
    }

    /// "0:07" · "3:25" · "1:02:03" — whole seconds, rounded to the nearest like Finder.
    public static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        let two: (Int) -> String = { $0 < 10 ? "0\($0)" : "\($0)" }
        return h > 0 ? "\(h):\(two(m)):\(two(s))" : "\(m):\(two(s))"
    }

    /// What kind of facts to look for in a file of this content type: the app reads only what the type can have, so a text file
    /// never wakes AVFoundation.
    public enum Source: Sendable, Equatable { case image, audiovisual, pdf, none }

    /// Chooses the reader from the file's type identifier and extension. A folder has nothing.
    public static func source(contentType: String?, ext: String, isFolder: Bool) -> Source {
        if isFolder { return .none }
        if let t = contentType {
            if t == "com.adobe.pdf" { return .pdf }
            if t.hasPrefix("public.image") || t.hasPrefix("com.compuserve.gif") || t.hasPrefix("com.adobe.photoshop") || t == "public.heic" { return .image }
            if t.hasPrefix("public.audio") || t.hasPrefix("public.movie") || t.hasPrefix("public.video") || t == "com.apple.quicktime-movie" || t.hasPrefix("public.mpeg") {
                return .audiovisual
            }
        }
        switch ext.lowercased() {
        case "pdf": return .pdf
        case "png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "ico", "icns", "psd", "raw", "dng", "cr2", "nef", "arw", "avif": return .image
        case "mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "mp4", "m4v", "mov", "avi", "mkv", "webm", "3gp": return .audiovisual
        default: return .none
        }
    }
}
