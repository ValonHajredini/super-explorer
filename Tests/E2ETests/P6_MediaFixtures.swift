import AVFoundation
import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

/// Real media files, made by AVFoundation itself (no ffmpeg, no checked-in binary): a short H.264 video, tones in AIFF / WAV /
/// FLAC / AAC / M4A (with title, artist, album and a cover), a damaged file, and a movie that is 3 GB long on disk but a few KB
/// of data. The one file AVFoundation cannot write, an MP3, is put together from silent frames and an ID3 tag.
enum P6MediaFixtures {
    // MARK: video

    /// An H.264 video of `seconds` at `fps`: a moving sun over a sky whose colour changes, "P6" and the frame's number on it.
    /// The movie's index is at the end of the file (as an encoder that is still recording writes it), which is what a
    /// truncated copy of it loses.
    static func video(at url: URL, width: Int = 640, height: Int = 360, seconds: Int = 2, fps: Int = 15, container: AVFileType = .mp4) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: container)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
        guard writer.startWriting() else { throw Failure.writer(writer.error?.localizedDescription ?? "startWriting failed") }
        writer.startSession(atSourceTime: .zero)
        let frames = seconds * fps
        for index in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(4)) }
            guard let pool = adaptor.pixelBufferPool else { throw Failure.writer("no pixel buffer pool") }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw Failure.writer("no pixel buffer") }
            draw(frame: index, of: frames, into: buffer, width: width, height: height)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) else {
                throw Failure.writer(writer.error?.localizedDescription ?? "append failed")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.writer(writer.error?.localizedDescription ?? "not completed") }
    }

    private static func draw(frame: Int, of frames: Int, into buffer: CVPixelBuffer, width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        let t = CGFloat(frame) / CGFloat(max(1, frames - 1))
        let w = CGFloat(width), h = CGFloat(height)
        let space = CGColorSpaceCreateDeviceRGB()
        let sky = [
            CGColor(red: 0.20 + 0.15 * t, green: 0.42, blue: 0.86 - 0.2 * t, alpha: 1),
            CGColor(red: 0.95, green: 0.60 + 0.1 * t, blue: 0.30 + 0.2 * t, alpha: 1),
        ]
        let gradient = CGGradient(colorsSpace: space, colors: sky as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: h), end: CGPoint(x: w, y: 0), options: [])
        context.setFillColor(CGColor(red: 0.98, green: 0.85, blue: 0.40, alpha: 1))
        context.fillEllipse(in: CGRect(x: w * (0.1 + 0.7 * t), y: h * 0.5, width: h * 0.26, height: h * 0.26))
        context.setFillColor(CGColor(red: 0.23, green: 0.47, blue: 0.31, alpha: 1))
        context.fillEllipse(in: CGRect(x: -w * 0.2, y: -h * 0.7, width: w * 1.4, height: h * 1.1))
        // a bar that grows: the frames are visibly different from each other
        context.setFillColor(CGColor(gray: 1, alpha: 0.9))
        context.fill(CGRect(x: w * 0.06, y: h * 0.08, width: w * 0.88 * t, height: h * 0.04))
    }

    // MARK: audio

    /// A sine tone of `seconds` as a file of the type its extension names: 16-bit PCM for `.aiff` / `.wav` / `.caf`, FLAC for
    /// `.flac`, a bare AAC stream (ADTS) for `.aac`. Mono.
    static func tone(at url: URL, seconds: Double = 1.5, frequency: Double = 440, sampleRate: Double = 22050) throws {
        try? FileManager.default.removeItem(at: url)
        let ext = url.pathExtension.lowercased()
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1]
        switch ext {
        case "flac":
            settings[AVFormatIDKey] = kAudioFormatFLAC
            settings[AVLinearPCMBitDepthKey] = 16
        case "aac":
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
        default:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 16
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = ext == "aiff" || ext == "aif"
        }
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = AVAudioFrameCount(seconds * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { throw Failure.writer("no buffer") }
        buffer.frameLength = frames
        let samples = buffer.floatChannelData![0]
        for i in 0..<Int(frames) { samples[i] = Float(0.4 * sin(2 * Double.pi * frequency * Double(i) / sampleRate)) }
        try file.write(from: buffer)
    }

    /// An MP3 of `seconds` of silence with ID3v2.4 tags (title, artist, album, a PNG cover), written byte by byte: macOS has an
    /// MP3 decoder and no encoder. A frame of MPEG-1 Layer III (128 kbit/s, 44.1 kHz, mono) is 417 bytes for 1152 samples, and
    /// one whose side information is all zeros decodes to silence.
    static func mp3(at url: URL, seconds: Double = 2, title: String? = nil, artist: String? = nil, album: String? = nil, cover: Data? = nil) throws {
        func syncsafe(_ n: Int) -> [UInt8] { [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)] }
        func frame(_ id: String, _ body: [UInt8]) -> [UInt8] { Array(id.utf8) + syncsafe(body.count) + [0, 0] + body }
        func text(_ id: String, _ value: String?) -> [UInt8] { value.map { frame(id, [3] + Array($0.utf8)) } ?? [] }  // 3 = UTF-8
        var tags = text("TIT2", title) + text("TPE1", artist) + text("TALB", album)
        if let cover { tags += frame("APIC", [0] + Array("image/png".utf8) + [0, 3, 0] + Array(cover)) }  // 3 = front cover
        var data = Data()
        if !tags.isEmpty { data.append(contentsOf: Array("ID3".utf8) + [4, 0, 0] + syncsafe(tags.count) + tags) }
        let silence: [UInt8] = [0xFF, 0xFB, 0x90, 0xC4] + [UInt8](repeating: 0, count: 417 - 4)
        for _ in 0..<Int((seconds * 44100 / 1152).rounded(.up)) { data.append(contentsOf: silence) }
        try data.write(to: url)
    }

    /// An AAC `.m4a` of a tone with iTunes tags: title, artist, album and a cover (a PNG).
    static func taggedM4A(at url: URL, title: String, artist: String, album: String, cover: Data?, seconds: Double = 2.5) async throws {
        let source = url.deletingLastPathComponent().appendingPathComponent(".tone-\(UUID().uuidString.prefix(6)).aiff")
        defer { try? FileManager.default.removeItem(at: source) }
        try tone(at: source, seconds: seconds)
        try? FileManager.default.removeItem(at: url)

        func item(_ identifier: AVMetadataIdentifier, _ value: NSCopying & NSObjectProtocol, _ type: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            item.dataType = type
            item.extendedLanguageTag = "und"
            return item
        }
        var metadata = [
            item(.iTunesMetadataSongName, title as NSString, kCMMetadataBaseDataType_UTF8 as String),
            item(.iTunesMetadataArtist, artist as NSString, kCMMetadataBaseDataType_UTF8 as String),
            item(.iTunesMetadataAlbum, album as NSString, kCMMetadataBaseDataType_UTF8 as String),
        ]
        if let cover { metadata.append(item(.iTunesMetadataCoverArt, cover as NSData, kCMMetadataBaseDataType_PNG as String)) }

        guard let session = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A) else {
            throw Failure.writer("no export session")
        }
        session.metadata = metadata
        try await session.export(to: url, as: .m4a)
    }

    // MARK: pictures

    /// A square cover with a recognisable shape (so a screenshot shows it is a cover, not the placeholder).
    static func cover(side: Int = 300) -> Data {
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let s = CGFloat(side)
        let colors = [CGColor(red: 0.85, green: 0.28, blue: 0.40, alpha: 1), CGColor(red: 0.28, green: 0.20, blue: 0.62, alpha: 1)]
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
        context.setFillColor(CGColor(gray: 1, alpha: 0.85))
        context.fillEllipse(in: CGRect(x: s * 0.2, y: s * 0.2, width: s * 0.6, height: s * 0.6))
        context.setFillColor(CGColor(red: 0.28, green: 0.20, blue: 0.62, alpha: 1))
        context.fillEllipse(in: CGRect(x: s * 0.38, y: s * 0.38, width: s * 0.24, height: s * 0.24))
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    // MARK: damaged and huge

    /// The first `fraction` of `source`'s bytes: the movie's index is at the end of an `AVAssetWriter` file, so this does not play.
    static func truncated(_ source: URL, to url: URL, fraction: Double = 0.5) throws {
        let data = try Data(contentsOf: source)
        try data.prefix(Int(Double(data.count) * fraction)).write(to: url)
    }

    /// A well-formed MPEG-4 file that holds nothing: the type box and a movie header, no track. It opens without an error, so
    /// it is the file that only "is there anything to play?" turns down.
    static func movieWithoutTracks(at url: URL) throws {
        func be32(_ n: UInt32) -> [UInt8] { [UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] }
        func box(_ type: String, _ body: [UInt8]) -> [UInt8] { be32(UInt32(body.count + 8)) + Array(type.utf8) + body }
        var header: [UInt8] = [0, 0, 0, 0]  // version 0, no flags
        header += be32(0) + be32(0) + be32(600) + be32(0)  // created, modified, time scale, duration
        header += be32(0x0001_0000) + [0x01, 0x00] + [UInt8](repeating: 0, count: 10)  // rate 1.0, volume 1.0, reserved
        for value: UInt32 in [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000] { header += be32(value) }  // the unit matrix
        header += [UInt8](repeating: 0, count: 24) + be32(1)  // predefined, next track id
        let file = box("ftyp", Array("isom".utf8) + be32(0x200) + Array("isommp41".utf8)) + box("moov", box("mvhd", header))
        try Data(file).write(to: url)
    }

    /// The first bytes of a Matroska file (`.mkv`): a real container macOS has no reader for.
    static func matroskaStub(at url: URL) throws {
        var data = Data([0x1A, 0x45, 0xDF, 0xA3, 0x93, 0x42, 0x82, 0x88] + Array("matroska".utf8) + [0x42, 0x87, 0x81, 0x04, 0x42, 0x85, 0x81, 0x02])
        data.append(Data(count: 4096))
        try data.write(to: url)
    }

    /// `source` followed by one `free` box that claims `gigabytes` GB: a sparse hole, so the file is that long and a few KB on
    /// disk. A player that skips unknown boxes must reach the movie without reading what is inside.
    static func huge(_ source: URL, to url: URL, gigabytes: Int = 3) throws {
        try? FileManager.default.removeItem(at: url)
        var data = try Data(contentsOf: source)
        let hole = UInt64(gigabytes) * 1_073_741_824
        let box = UInt32(truncatingIfNeeded: hole)  // a 32-bit box size: up to 4 GB − 1
        data.append(contentsOf: [UInt8(box >> 24), UInt8((box >> 16) & 0xFF), UInt8((box >> 8) & 0xFF), UInt8(box & 0xFF)])
        data.append(contentsOf: Array("free".utf8))
        try data.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(data.count) - 8 + hole)
    }

    enum Failure: Error, CustomStringConvertible {
        case writer(String)
        var description: String {
            switch self { case .writer(let text): "fixture media: \(text)" }
        }
    }
}
