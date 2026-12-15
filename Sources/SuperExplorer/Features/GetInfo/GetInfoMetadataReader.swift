import AVFoundation
import CoreMedia
import CoreServices
import Foundation
import ImageIO
import PDFKit
import SuperExplorerCore

/// Reads what a file says about its contents for "More Info" and "Last opened": ImageIO for pictures, AVFoundation for movies and
/// sound, PDFKit for PDFs, then Spotlight to fill what is still missing (HEIC sizes, Office page counts) and for the date the file
/// was last opened. Every call runs off the main thread (`@concurrent`) and only the reader the file's type needs is woken.
nonisolated enum GetInfoMetadataReader {
    @concurrent static func read(url: URL, contentType: String?, ext: String) async -> GetInfoMetadata {
        var metadata = GetInfoMetadata()
        switch GetInfoMoreInfo.source(contentType: contentType, ext: ext, isFolder: false) {
        case .image: readImage(url, into: &metadata)
        case .audiovisual: await readMedia(url, into: &metadata)
        case .pdf: readPDF(url, into: &metadata)
        case .none: break
        }
        readSpotlight(url, into: &metadata)
        // a "title" that is only the file's own name says nothing (Spotlight fills it in for plain text and Markdown)
        let name = url.lastPathComponent
        if let title = metadata.title, title == name || title == (name as NSString).deletingPathExtension { metadata.title = nil }
        return metadata
    }

    // MARK: pictures

    private static func readImage(_ url: URL, into metadata: inout GetInfoMetadata) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any]
        else { return }
        metadata.pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        metadata.pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        metadata.dpiX = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue
        metadata.dpiY = (properties[kCGImagePropertyDPIHeight] as? NSNumber)?.doubleValue
        metadata.colorSpace = properties[kCGImagePropertyColorModel] as? String
        metadata.colorProfile = properties[kCGImagePropertyProfileName] as? String
        metadata.hasAlpha = (properties[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue
    }

    // MARK: movies and sound

    private static func readMedia(_ url: URL, into metadata: inout GetInfoMetadata) async {
        let asset = MediaProbe.asset(url)  // never follows a reference to the network (H1)
        if let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0 {
            metadata.durationSeconds = duration.seconds
        }
        guard let tracks = try? await asset.load(.tracks) else { return }
        var codecs: [String] = []
        for track in tracks {
            if track.mediaType == .video, metadata.pixelWidth == nil, let size = try? await track.load(.naturalSize) {
                let transform = (try? await track.load(.preferredTransform)) ?? .identity
                let shown = size.applying(transform)  // a phone movie shot upright is stored sideways
                metadata.pixelWidth = Int(abs(shown.width).rounded())
                metadata.pixelHeight = Int(abs(shown.height).rounded())
            }
            for description in (try? await track.load(.formatDescriptions)) ?? [] {
                let name = codecName(CMFormatDescriptionGetMediaSubType(description))
                if !codecs.contains(name) { codecs.append(name) }
            }
        }
        metadata.codecs = codecs
    }

    /// Finder's words for the codecs people know; anything else is its four-letter code.
    static func codecName(_ type: FourCharCode) -> String {
        let code = String(
            (0..<4).map { Character(UnicodeScalar(UInt8((type >> UInt32(24 - 8 * $0)) & 0xFF))) }
        ).trimmingCharacters(in: .whitespaces)
        switch code {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC"
        case "mp4a": return "AAC"
        case "alac": return "Apple Lossless"
        case ".mp3", "mp3": return "MP3"
        case "lpcm", "sowt", "twos", "in24", "in32", "fl32": return "Linear PCM"
        case "ap4h", "ap4x", "apch", "apcn", "apcs", "apco": return "Apple ProRes"
        case "jpeg", "mjpa": return "Motion JPEG"
        case "ac-3": return "Dolby Digital"
        case "ec-3": return "Dolby Digital Plus"
        case "flac": return "FLAC"
        case "opus": return "Opus"
        case "av01": return "AV1"
        default: return code
        }
    }

    // MARK: PDF

    private static func readPDF(_ url: URL, into metadata: inout GetInfoMetadata) {
        guard let document = PDFDocument(url: url) else { return }
        if document.pageCount > 0 { metadata.pageCount = document.pageCount }
        let attributes = document.documentAttributes ?? [:]
        if let title = attributes[PDFDocumentAttribute.titleAttribute] as? String, !title.isEmpty { metadata.title = title }
        if let author = attributes[PDFDocumentAttribute.authorAttribute] as? String, !author.isEmpty { metadata.authors = [author] }
    }

    // MARK: Spotlight

    private static func readSpotlight(_ url: URL, into metadata: inout GetInfoMetadata) {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return }
        metadata.lastOpened = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        if metadata.pixelWidth == nil,
            let w = (MDItemCopyAttribute(item, kMDItemPixelWidth) as? NSNumber)?.intValue,
            let h = (MDItemCopyAttribute(item, kMDItemPixelHeight) as? NSNumber)?.intValue, w > 0, h > 0
        {
            metadata.pixelWidth = w
            metadata.pixelHeight = h
        }
        if metadata.durationSeconds == nil, let seconds = (MDItemCopyAttribute(item, kMDItemDurationSeconds) as? NSNumber)?.doubleValue, seconds > 0 {
            metadata.durationSeconds = seconds
        }
        if metadata.pageCount == nil, let pages = (MDItemCopyAttribute(item, kMDItemNumberOfPages) as? NSNumber)?.intValue, pages > 0 {
            metadata.pageCount = pages
        }
        if metadata.title == nil, let title = MDItemCopyAttribute(item, kMDItemTitle) as? String, !title.isEmpty { metadata.title = title }
        if metadata.authors.isEmpty, let authors = MDItemCopyAttribute(item, kMDItemAuthors) as? [String] { metadata.authors = authors }
    }
}
