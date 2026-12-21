import Foundation

// NB16 (rule book §23.5): one Bluetooth link can carry either NB14's share channel or ONE passed-on envelope. The first frame says which. This is the whole decision,
// pure, so the app's and the helper's incoming-link code cannot disagree.

/// Frames on a passed-on link are NB14's frames (`length(4, BE, = 1 + body) ‖ type(1) ‖ body`) with their own type. A link carries exactly one such frame.
public enum SuperDropPassOnLink {
    /// The first frame's type of a passed-on envelope (NB14 uses 1, 2 and 3).
    public static let frameType: UInt8 = 0x10
    /// The first frame's type of a "who is near" message (§23.6): the same one-frame link, a message of its own.
    public static let nearFrameType: UInt8 = 0x11
    /// A link that has said nothing for this long is cut (NB14's handshake timer, the same 10 s).
    public static let idleSeconds = 10.0

    public static func encode(envelope: [UInt8]) -> Data {
        var out = Data(capacity: 5 + envelope.count)
        let length = UInt32(1 + envelope.count)
        out.append(contentsOf: [UInt8(length >> 24 & 0xff), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)])
        out.append(frameType)
        out.append(contentsOf: envelope)
        return out
    }

    public static func encode(whoIsNear message: [UInt8]) -> Data {
        var out = Data(capacity: 5 + message.count)
        let length = UInt32(1 + message.count)
        out.append(contentsOf: [UInt8(length >> 24 & 0xff), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)])
        out.append(nearFrameType)
        out.append(contentsOf: message)
        return out
    }

    /// What to do with a NEW incoming link while one that has not shown its first frame yet may hold the channel (§23.6). One such link is held at a time (NB14 §21.3: nothing else is
    /// looked at while a computer nobody classified holds the channel), but a link that stays silent can never keep a real computer out for ever: a real one writes its first frame the moment
    /// it is connected, so the silent holder is **evicted by the next arrival once it has been silent for half the cut-off** (5 s of the 10). A silent passer-by that reconnects every 10 s
    /// therefore delays a real link by at most 5 s and a retry gets through; it never holds the channel against two arrivals in a row.
    public enum Admission: Equatable, Sendable {
        case take
        case refuse
        case evictSilentAndTake

        public static func decide(silentHolderAge: Double?, idleSeconds: Double = SuperDropPassOnLink.idleSeconds) -> Admission {
            guard let age = silentHolderAge else { return .take }
            return age >= idleSeconds / 2 ? .evictSilentAndTake : .refuse
        }
    }

    public enum Verdict: Equatable, Sendable {
        /// Fewer than five bytes so far.
        case needMore
        /// Not ours: hand every byte read so far to NB14's reader, exactly as if it had been first.
        case shareChannel(replay: [UInt8])
        /// A whole envelope arrived (nothing after it is read; the link is done after one frame).
        case envelope([UInt8])
        /// A whole who-is-near message arrived (same rules: one frame, nothing after it).
        case whoIsNear([UInt8])
        /// Still reading the envelope's frame.
        case reading
        /// The first frame is unknown, too large or too small, or something follows the envelope: the link is closed. Nothing is passed on and nothing is stored.
        case close(String)
    }

    /// Reads the start of an incoming link. Feed it bytes as they come; once it has said anything but `needMore` / `reading` the answer is final.
    public struct Dispatcher: Sendable {
        private var buffer: [UInt8] = []
        private var decided = false

        public init() {}

        public mutating func append(_ bytes: [UInt8]) -> Verdict {
            guard !decided else { return .close("after the end") }
            buffer += bytes
            guard buffer.count >= 5 else { return .needMore }
            let length = Int(buffer[0]) << 24 | Int(buffer[1]) << 16 | Int(buffer[2]) << 8 | Int(buffer[3])
            let type = buffer[4]
            switch type {
            case SuperDropShareFrame.typeInit, SuperDropShareFrame.typeResponse, SuperDropShareFrame.typeSealed:
                decided = true
                return .shareChannel(replay: buffer)
            case frameType:
                let body = length - 1
                guard body >= SuperDropPassOn.headerBytes, body <= SuperDropPassOn.maxEnvelopeBytes else {
                    decided = true
                    return .close("envelope size")
                }
                if buffer.count < 4 + length { return .reading }
                decided = true
                guard buffer.count == 4 + length else { return .close("bytes after the envelope") }
                return .envelope(Array(buffer[5..<(4 + length)]))
            case nearFrameType:
                let body = length - 1
                guard body >= SuperDropWhoIsNear.headerBytes, body <= SuperDropWhoIsNear.headerBytes + SuperDropWhoIsNear.maxEntries * SuperDropWhoIsNear.entryBytes else {
                    decided = true
                    return .close("message size")
                }
                if buffer.count < 4 + length { return .reading }
                decided = true
                guard buffer.count == 4 + length else { return .close("bytes after the message") }
                return .whoIsNear(Array(buffer[5..<(4 + length)]))
            default:
                decided = true
                return .close("unknown first frame")
            }
        }
    }
}
