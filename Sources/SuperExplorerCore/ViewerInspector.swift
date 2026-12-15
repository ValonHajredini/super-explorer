import CoreGraphics
import Foundation
import ImageIO

/// What a picture's file says about itself (X18's inspector, as Preview's shows it): size, colour, camera, exposure, the place it was
/// taken. Read from the file's header only (`CGImageSourceCopyPropertiesAtIndex` does not decode the picture).
public struct PictureMetadata: Sendable, Equatable {
    public var typeIdentifier: String?
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// EXIF / TIFF orientation 1…8 (1 when the file says nothing).
    public var orientation = ImageOrientation.normal
    public var dpiWidth: Double?
    public var dpiHeight: Double?
    /// "RGB", "Gray", "CMYK", "Lab".
    public var colorModel: String?
    public var profileName: String?
    public var depth: Int?
    public var hasAlpha: Bool?
    public var make: String?
    public var model: String?
    public var lens: String?
    public var software: String?
    public var exposureTime: Double?
    public var fNumber: Double?
    public var iso: Int?
    public var focalLength: Double?
    public var focalLength35mm: Double?
    /// The EXIF flash bit field.
    public var flash: Int?
    public var dateTaken: Date?
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?
    /// How many pictures the file holds (a GIF's frames, a multi-page TIFF).
    public var imageCount = 1

    public init() {}

    /// What the picture looks like once its orientation is applied.
    public var displayWidth: Int? { ImageOrientation.swapsAxes(orientation) ? pixelHeight : pixelWidth }
    public var displayHeight: Int? { ImageOrientation.swapsAxes(orientation) ? pixelWidth : pixelHeight }

    public var hasPlace: Bool { latitude != nil && longitude != nil }

    /// Read `url`'s header. `nil` when ImageIO cannot open it (an SVG, a PSD it has no reader for…): the inspector then shows the file's facts only.
    public static func read(_ url: URL) -> PictureMetadata? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(source) > 0, let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        var meta = PictureMetadata()
        meta.typeIdentifier = CGImageSourceGetType(source) as String?
        meta.imageCount = CGImageSourceGetCount(source)
        func int(_ dict: [CFString: Any]?, _ key: CFString) -> Int? { (dict?[key] as? NSNumber)?.intValue }
        func double(_ dict: [CFString: Any]?, _ key: CFString) -> Double? { (dict?[key] as? NSNumber)?.doubleValue }
        func string(_ dict: [CFString: Any]?, _ key: CFString) -> String? {
            let text = (dict?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return text?.isEmpty == false ? text : nil
        }
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any]

        meta.pixelWidth = int(props, kCGImagePropertyPixelWidth)
        meta.pixelHeight = int(props, kCGImagePropertyPixelHeight)
        meta.orientation = ImageOrientation.sanitized(int(props, kCGImagePropertyOrientation) ?? int(tiff, kCGImagePropertyTIFFOrientation))
        meta.dpiWidth = double(props, kCGImagePropertyDPIWidth)
        meta.dpiHeight = double(props, kCGImagePropertyDPIHeight)
        meta.colorModel = string(props, kCGImagePropertyColorModel)
        meta.profileName = string(props, kCGImagePropertyProfileName)
        meta.depth = int(props, kCGImagePropertyDepth)
        meta.hasAlpha = (props[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue
        meta.make = string(tiff, kCGImagePropertyTIFFMake)
        meta.model = string(tiff, kCGImagePropertyTIFFModel)
        meta.software = string(tiff, kCGImagePropertyTIFFSoftware)
        meta.lens = string(exif, kCGImagePropertyExifLensModel)
        meta.exposureTime = double(exif, kCGImagePropertyExifExposureTime)
        meta.fNumber = double(exif, kCGImagePropertyExifFNumber)
        meta.iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue
        meta.focalLength = double(exif, kCGImagePropertyExifFocalLength)
        meta.focalLength35mm = double(exif, kCGImagePropertyExifFocalLenIn35mmFilm)
        meta.flash = int(exif, kCGImagePropertyExifFlash)
        meta.dateTaken = ViewerInspector.parseExifDate(string(exif, kCGImagePropertyExifDateTimeOriginal), offset: string(exif, kCGImagePropertyExifOffsetTimeOriginal))
        if var latitude = double(gps, kCGImagePropertyGPSLatitude), var longitude = double(gps, kCGImagePropertyGPSLongitude) {
            if string(gps, kCGImagePropertyGPSLatitudeRef)?.uppercased() == "S" { latitude = -abs(latitude) }
            if string(gps, kCGImagePropertyGPSLongitudeRef)?.uppercased() == "W" { longitude = -abs(longitude) }
            meta.latitude = latitude
            meta.longitude = longitude
            if let altitude = double(gps, kCGImagePropertyGPSAltitude) {
                meta.altitude = int(gps, kCGImagePropertyGPSAltitudeRef) == 1 ? -abs(altitude) : altitude
            }
        }
        return meta
    }
}

/// What the file system says about the item on show.
public struct ViewerFileFacts: Sendable, Equatable {
    public var kind: String
    public var size: Int64?
    public var created: Date?
    public var modified: Date?
    public var whereFrom: String?

    public init(kind: String, size: Int64? = nil, created: Date? = nil, modified: Date? = nil, whereFrom: String? = nil) {
        self.kind = kind
        self.size = size
        self.created = created
        self.modified = modified
        self.whereFrom = whereFrom
    }
}

/// What a video's header says (P6's `MediaFacts` plus the data rate the inspector adds).
public struct ViewerVideoFacts: Sendable, Equatable {
    public var duration: Double?
    public var width: Int?
    public var height: Int?
    public var frameRate: Double?
    public var codecs: [String]
    /// Bits per second (the tracks' estimate).
    public var dataRate: Double?

    public init(duration: Double? = nil, width: Int? = nil, height: Int? = nil, frameRate: Double? = nil, codecs: [String] = [], dataRate: Double? = nil) {
        self.duration = duration
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.codecs = codecs
        self.dataRate = dataRate
    }
}

/// One line of the inspector: a stable id (the accessibility identifier and the test handle), the label and the value.
public struct InspectorRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var value: String

    public init(_ id: String, _ label: String, _ value: String) {
        self.id = id
        self.label = label
        self.value = value
    }
}

public struct InspectorSection: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var rows: [InspectorRow]

    public init(_ id: String, _ title: String, _ rows: [InspectorRow]) {
        self.id = id
        self.title = title
        self.rows = rows
    }
}

/// **The viewer's inspector, as words (X18).** The facts Preview's inspector shows for a picture — dimensions, size, kind, dates,
/// colour, DPI, camera, lens, exposure, ISO, focal length, flash, date taken, the place — and for a video — duration, dimensions,
/// frame rate, codecs, data rate — built into sections of labelled rows. A fact the file does not have has no row (a screenshot shows
/// no camera section); nothing here asks the system.
public enum ViewerInspector {
    // MARK: sections

    public static func sections(
        picture: PictureMetadata?, file: ViewerFileFacts, now: Date = Date(), timeZone: TimeZone = .current, locale: Locale = .current
    ) -> [InspectorSection] {
        var general: [InspectorRow] = []
        if let picture, let w = picture.displayWidth, let h = picture.displayHeight, w > 0, h > 0 {
            general.append(InspectorRow("dimensions", String(localized: "Dimensions"), dimensions(width: w, height: h, locale: locale)))
        }
        general += fileRows(file, now: now)
        if let picture {
            if let dpi = dpi(width: picture.dpiWidth, height: picture.dpiHeight, locale: locale) { general.append(InspectorRow("dpi", String(localized: "Resolution"), dpi)) }
            if let model = colorModel(picture.colorModel) { general.append(InspectorRow("color-model", String(localized: "Color Model"), model)) }
            if let profile = picture.profileName { general.append(InspectorRow("profile", String(localized: "Color Profile"), profile)) }
            if let depth = picture.depth { general.append(InspectorRow("depth", String(localized: "Depth"), self.depth(depth))) }
            if picture.hasAlpha == true { general.append(InspectorRow("alpha", String(localized: "Alpha Channel"), String(localized: "Yes"))) }
            if picture.imageCount > 1 { general.append(InspectorRow("frames", String(localized: "Images"), String(picture.imageCount))) }
        }
        var result = [InspectorSection("general", String(localized: "General"), general)]

        guard let picture else { return result }
        var camera: [InspectorRow] = []
        if let make = picture.make { camera.append(InspectorRow("make", String(localized: "Camera Make"), make)) }
        if let model = picture.model { camera.append(InspectorRow("model", String(localized: "Camera Model"), model)) }
        if let lens = picture.lens { camera.append(InspectorRow("lens", String(localized: "Lens"), lens)) }
        if let software = picture.software { camera.append(InspectorRow("software", String(localized: "Software"), software)) }
        if let taken = picture.dateTaken {
            camera.append(InspectorRow("date-taken", String(localized: "Date Taken"), dateTaken(taken, timeZone: timeZone)))
        }
        if !camera.isEmpty { result.append(InspectorSection("camera", String(localized: "Camera"), camera)) }

        var exposure: [InspectorRow] = []
        if let time = picture.exposureTime, let text = exposureTime(time, locale: locale) { exposure.append(InspectorRow("exposure", String(localized: "Exposure Time"), text)) }
        if let f = picture.fNumber, let text = fNumber(f, locale: locale) { exposure.append(InspectorRow("aperture", String(localized: "Aperture"), text)) }
        if let iso = picture.iso, iso > 0 { exposure.append(InspectorRow("iso", String(localized: "ISO"), String(iso))) }
        if let length = picture.focalLength, let text = focalLength(length, in35mm: picture.focalLength35mm, locale: locale) {
            exposure.append(InspectorRow("focal-length", String(localized: "Focal Length"), text))
        }
        if let flash = picture.flash { exposure.append(InspectorRow("flash", String(localized: "Flash"), self.flash(flash))) }
        if !exposure.isEmpty { result.append(InspectorSection("exposure", String(localized: "Exposure"), exposure)) }

        if let latitude = picture.latitude, let longitude = picture.longitude {
            var place = [
                InspectorRow("latitude", String(localized: "Latitude"), coordinate(latitude, positive: String(localized: "North"), negative: String(localized: "South"))),
                InspectorRow("longitude", String(localized: "Longitude"), coordinate(longitude, positive: String(localized: "East"), negative: String(localized: "West"))),
            ]
            if let altitude = picture.altitude { place.append(InspectorRow("altitude", String(localized: "Altitude"), self.altitude(altitude))) }
            result.append(InspectorSection("location", String(localized: "Location"), place))
        }
        return result
    }

    public static func sections(video: ViewerVideoFacts?, file: ViewerFileFacts, now: Date = Date(), locale: Locale = .current) -> [InspectorSection] {
        var general: [InspectorRow] = []
        if let video {
            if let seconds = video.duration { general.append(InspectorRow("duration", String(localized: "Duration"), PreviewMediaFormat.duration(seconds))) }
            if let w = video.width, let h = video.height, w > 0, h > 0 {
                general.append(InspectorRow("dimensions", String(localized: "Dimensions"), dimensions(width: w, height: h, locale: locale)))
            }
        }
        general += fileRows(file, now: now)
        var result = [InspectorSection("general", String(localized: "General"), general)]
        guard let video else { return result }
        var details: [InspectorRow] = []
        if let rate = video.frameRate, rate > 0 { details.append(InspectorRow("frame-rate", String(localized: "Frame Rate"), PreviewMediaFormat.frameRate(rate))) }
        if let codecs = PreviewMediaFormat.codecs(video.codecs) { details.append(InspectorRow("codecs", String(localized: "Codecs"), codecs)) }
        if let bits = video.dataRate, let text = dataRate(bits, locale: locale) { details.append(InspectorRow("data-rate", String(localized: "Data Rate"), text)) }
        if !details.isEmpty { result.append(InspectorSection("video", String(localized: "Video"), details)) }
        return result
    }

    /// Kind, size, created, modified — the rows both kinds of item share.
    private static func fileRows(_ file: ViewerFileFacts, now: Date) -> [InspectorRow] {
        var rows = [InspectorRow("kind", String(localized: "Kind"), file.kind)]
        if let size = file.size {
            let text = GetInfoFormat.fileSize(logical: size, allocated: size)
            rows.append(InspectorRow("size", String(localized: "File Size"), text.primary))
        }
        rows.append(InspectorRow("created", String(localized: "Created"), GetInfoFormat.dateRow(file.created, now: now)))
        rows.append(InspectorRow("modified", String(localized: "Modified"), GetInfoFormat.dateRow(file.modified, now: now)))
        if let from = file.whereFrom { rows.append(InspectorRow("where-from", String(localized: "Where From"), from)) }
        return rows
    }

    // MARK: the facts as words

    /// A number as the user's language writes it (decimal comma or point): whole when it is whole, else one decimal, unless `fractionDigits` says.
    static func number(_ value: Double, fractionDigits: ClosedRange<Int>? = nil, locale: Locale = .current) -> String {
        let digits = fractionDigits ?? (value == value.rounded() ? 0...0 : 1...1)
        return value.formatted(.number.precision(.fractionLength(digits)).grouping(.never).locale(locale))
    }

    /// "4032 × 3024 (12.2 MP)"; under a megapixel no count.
    public static func dimensions(width: Int, height: Int, locale: Locale = .current) -> String {
        let base = ImageZoom.dimensions(width: width, height: height)
        let megapixels = Double(width) * Double(height) / 1_000_000
        return megapixels >= 1 ? "\(base) (\(String(localized: "\(number(megapixels, fractionDigits: 1...1, locale: locale)) MP")))" : base
    }

    /// 1/250 s for a fast shutter, "2.5 s" for a slow one. `nil` for a time that is not a time.
    public static func exposureTime(_ seconds: Double, locale: Locale = .current) -> String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        if seconds < 0.4 { return "1/\(Int((1 / seconds).rounded())) s" }
        let rounded = (seconds * 10).rounded() / 10
        return "\(number(rounded, locale: locale)) s"
    }

    /// "ƒ/2.8".
    public static func fNumber(_ value: Double, locale: Locale = .current) -> String? {
        guard value.isFinite, value > 0 else { return nil }
        let rounded = (value * 10).rounded() / 10
        return "ƒ/\(number(rounded, locale: locale))"
    }

    /// "35 mm", or "6.8 mm (24 mm equivalent)" when the file says what it is on a 35 mm camera.
    public static func focalLength(_ millimetres: Double, in35mm: Double?, locale: Locale = .current) -> String? {
        guard millimetres.isFinite, millimetres > 0 else { return nil }
        func mm(_ v: Double) -> String {
            number((v * 10).rounded() / 10, locale: locale)
        }
        if let equivalent = in35mm, equivalent > 0, abs(equivalent - millimetres) > 0.5 {
            return String(localized: "\(mm(millimetres)) mm (\(mm(equivalent)) mm equivalent)")
        }
        return String(localized: "\(mm(millimetres)) mm")
    }

    /// What the EXIF flash bit field says: "Fired", "Did not fire", "Fired (auto)", "No flash function".
    public static func flash(_ bits: Int) -> String {
        if bits & 0x20 != 0 { return String(localized: "No flash function") }
        let fired = bits & 0x1 != 0
        let mode = (bits >> 3) & 0x3
        let base = fired ? String(localized: "Fired") : String(localized: "Did not fire")
        switch mode {
        case 1: return String(localized: "\(base) (compulsory)")
        case 2: return String(localized: "\(base) (suppressed)")
        case 3: return String(localized: "\(base) (auto)")
        default: return base
        }
    }

    /// "72 dpi", "72 × 144 dpi"; `nil` for a file with none.
    public static func dpi(width: Double?, height: Double?, locale: Locale = .current) -> String? {
        guard let width, width > 0 else { return nil }
        func text(_ v: Double) -> String { number(v, locale: locale) }
        guard let height, height > 0, abs(height - width) > 0.05 else { return String(localized: "\(text(width)) dpi") }
        return String(localized: "\(text(width)) × \(text(height)) dpi")
    }

    public static func colorModel(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw {
        case "RGB": return "RGB"
        case "Gray": return String(localized: "Gray")
        case "CMYK": return "CMYK"
        case "Lab": return "Lab"
        default: return raw
        }
    }

    /// "8 bits per channel".
    public static func depth(_ bits: Int) -> String { String(localized: "\(bits) bits per channel") }

    /// "47° 22′ 37″ North" — degrees, minutes and seconds with the direction in words.
    public static func coordinate(_ value: Double, positive: String, negative: String) -> String {
        let magnitude = abs(value)
        var degrees = Int(magnitude)
        var minutes = Int((magnitude - Double(degrees)) * 60)
        var seconds = Int(((magnitude - Double(degrees)) * 60 - Double(minutes)) * 60 + 0.5)
        if seconds == 60 { seconds = 0; minutes += 1 }
        if minutes == 60 { minutes = 0; degrees += 1 }
        return "\(degrees)° \(minutes)′ \(seconds)″ \(value < 0 ? negative : positive)"
    }

    /// "412 m above sea level" / "3 m below sea level".
    public static func altitude(_ metres: Double) -> String {
        let rounded = Int(abs(metres).rounded())
        return metres < 0 ? String(localized: "\(rounded) m below sea level") : String(localized: "\(rounded) m above sea level")
    }

    /// "8.2 Mbps", "640 kbps".
    public static func dataRate(_ bitsPerSecond: Double, locale: Locale = .current) -> String? {
        guard bitsPerSecond.isFinite, bitsPerSecond > 0 else { return nil }
        if bitsPerSecond >= 1_000_000 { return String(localized: "\(number(bitsPerSecond / 1_000_000, fractionDigits: 1...1, locale: locale)) Mbps") }
        return String(localized: "\(Int((bitsPerSecond / 1000).rounded())) kbps")
    }

    /// The date a picture was taken, as a person reads it ("14 December 2026 at 09:30:15").
    public static func dateTaken(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.dateStyle = .long
        formatter.timeStyle = .medium
        return formatter.string(from: date)
    }

    /// EXIF's "2026:12:14 09:30:15" (+ "+01:00" when the file says the zone; the Mac's zone otherwise).
    public static func parseExifDate(_ text: String?, offset: String?, timeZone: TimeZone = .current) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        formatter.timeZone = timeZone
        if let offset, let seconds = zoneSeconds(offset), let zone = TimeZone(secondsFromGMT: seconds) { formatter.timeZone = zone }
        return formatter.date(from: text.trimmingCharacters(in: .whitespaces))
    }

    /// "+01:00" → 3600.
    static func zoneSeconds(_ offset: String) -> Int? {
        let text = offset.trimmingCharacters(in: .whitespaces)
        guard text.count == 6, let sign = text.first, sign == "+" || sign == "-", text[text.index(text.startIndex, offsetBy: 3)] == ":",
            let h = Int(text.dropFirst().prefix(2)), let m = Int(text.suffix(2))
        else { return nil }
        return (sign == "-" ? -1 : 1) * (h * 3600 + m * 60)
    }
}
