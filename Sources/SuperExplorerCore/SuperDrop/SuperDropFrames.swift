import Foundation

/// The framing of a Super Drop connection (NB2, rule book §9.1). After the TLS handshake the two computers speak in **frames**:
///
///     4 bytes  big-endian length N of everything after these four bytes  (N ≥ 1)
///     1 byte   type   1 = control, 2 = data
///     N − 1    payload
///
/// A control frame's payload is a UTF-8 JSON object (at most 64 KiB); a data frame's payload is an 8-byte big-endian **offset** and then
/// the bytes of a piece of the file (at least one byte, at most 8 MiB). Anything else — a bigger frame, a type other than 1 and 2, a
/// data frame with no bytes — ends the connection with no answer (`SuperDropFrameError`).
public enum SuperDropFrame: Equatable, Sendable {
    case control(Data)
    case data(offset: UInt64, bytes: Data)

    public static let typeControl: UInt8 = 1
    public static let typeData: UInt8 = 2
    /// The longest control payload (the JSON text).
    public static let maxControlBytes = 64 * 1024
    /// The longest piece of a file in one data frame.
    public static let maxPieceBytes = 8 * 1024 * 1024
    /// The longest value the length prefix may have: type byte + offset + a whole piece. (Bigger = `tooLarge` before a byte of the body is read.)
    public static let maxLength = 1 + 8 + maxPieceBytes

    /// The wire form.
    public func encoded() -> Data {
        switch self {
        case .control(let json):
            var out = Data(capacity: json.count + 5)
            Self.appendLength(json.count + 1, to: &out)
            out.append(Self.typeControl)
            out.append(json)
            return out
        case .data(let offset, let bytes):
            var out = Data(capacity: bytes.count + 13)
            Self.appendLength(bytes.count + 9, to: &out)
            out.append(Self.typeData)
            for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8((offset >> UInt64(shift)) & 0xFF)) }
            out.append(bytes)
            return out
        }
    }

    /// Several frames as one piece of bytes, in order (NB8: a small file's `file`, its data and its `fileend` go out in one send).
    public static func encodedBatch(_ frames: [SuperDropFrame]) -> Data {
        var out = Data()
        for frame in frames { out.append(frame.encoded()) }
        return out
    }

    /// The 13 bytes in front of a data frame's bytes (length, type, offset), so a caller that already holds the bytes can append them itself (NB8).
    public static func appendDataHeader(to data: inout Data, offset: UInt64, count: Int) {
        appendLength(count + 9, to: &data)
        data.append(typeData)
        for shift in stride(from: 56, through: 0, by: -8) { data.append(UInt8((offset >> UInt64(shift)) & 0xFF)) }
    }

    private static func appendLength(_ value: Int, to data: inout Data) {
        for shift in stride(from: 24, through: 0, by: -8) { data.append(UInt8((value >> shift) & 0xFF)) }
    }
}

/// Why a frame is not one: the connection is closed, nothing is answered (rule book §9.1).
public enum SuperDropFrameError: Error, Equatable, Sendable {
    /// The length is 0, or bigger than the type allows.
    case badLength
    case unknownType(UInt8)
    /// A data frame with no offset or no bytes.
    case badData
}

/// Cuts a stream of bytes into frames. Feed it what the network gave (any sizes), ask for frames until it answers `nil`. After an error the reader
/// is finished: it answers the same error for ever (the connection is to be closed).
public struct SuperDropFrameReader: Sendable {
    private var buffer = Data()
    private var consumed = 0
    private var failure: SuperDropFrameError?

    public init() {}

    /// Bytes held that are not a frame yet.
    public var pendingBytes: Int { buffer.count - consumed }

    public mutating func append(_ data: Data) {
        guard failure == nil else { return }
        buffer.append(data)
    }

    /// The next complete frame, `nil` when more bytes are needed, or the error that ends the connection.
    public mutating func next() -> Result<SuperDropFrame, SuperDropFrameError>? {
        if let failure { return .failure(failure) }
        let available = buffer.count - consumed
        guard available >= 4 else { return nil }
        let base = buffer.startIndex + consumed
        let length = (Int(buffer[base]) << 24) | (Int(buffer[base + 1]) << 16) | (Int(buffer[base + 2]) << 8) | Int(buffer[base + 3])
        guard length >= 1, length <= SuperDropFrame.maxLength else { return fail(.badLength) }
        guard available >= 5 else { return nil }
        let type = buffer[base + 4]
        switch type {
        case SuperDropFrame.typeControl:
            guard length - 1 <= SuperDropFrame.maxControlBytes else { return fail(.badLength) }
        case SuperDropFrame.typeData:
            guard length >= 10 else { return fail(.badData) }
        default:
            return fail(.unknownType(type))
        }
        guard available >= 4 + length else { return nil }
        if type == SuperDropFrame.typeControl {
            let payload = buffer.subdata(in: (base + 5)..<(base + 4 + length))
            consumed += 4 + length
            compactIfNeeded()
            return .success(.control(payload))
        }
        // one copy of the bytes, straight from the buffer (NB8: no second copy through an intermediate payload)
        var offset: UInt64 = 0
        for index in 0..<8 { offset = (offset << 8) | UInt64(buffer[base + 5 + index]) }
        let bytes = buffer.subdata(in: (base + 13)..<(base + 4 + length))
        consumed += 4 + length
        compactIfNeeded()
        return .success(.data(offset: offset, bytes: bytes))
    }

    private mutating func fail(_ error: SuperDropFrameError) -> Result<SuperDropFrame, SuperDropFrameError> {
        failure = error
        buffer = Data()
        consumed = 0
        return .failure(error)
    }

    /// Forget what was handed out, so a long connection does not keep every byte it ever saw.
    private mutating func compactIfNeeded() {
        if consumed == buffer.count {
            buffer = Data()
            consumed = 0
        } else if consumed > 1 << 20 {
            buffer = buffer.subdata(in: (buffer.startIndex + consumed)..<buffer.endIndex)
            consumed = 0
        }
    }
}
