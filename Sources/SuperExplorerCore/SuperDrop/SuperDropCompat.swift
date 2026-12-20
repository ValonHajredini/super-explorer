import Foundation

/// The app's version as the hello says it (`av`, rule book §2.1 / §19.4): 1 to 16 ASCII characters, digits and dots, starting and ending with a digit, never two dots in a row.
public enum SuperDropAppVersion {
    public static let maxLength = 16

    /// The text when it is a good `av`, else `nil`.
    public static func valid(_ text: String) -> String? {
        let bytes = Array(text.utf8)
        guard (1...maxLength).contains(bytes.count), bytes.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E }) else { return nil }
        guard bytes.first != 0x2E, bytes.last != 0x2E else { return nil }
        for index in 1..<max(bytes.count, 1) where bytes[index] == 0x2E && bytes[index - 1] == 0x2E { return nil }
        return text
    }

    /// `vmin` read from a TXT value or a hello member: a whole number from 1 to `newest`, else 1.
    public static func oldest(_ value: Int?, newest: Int) -> Int {
        guard let value, value >= 1, value <= newest else { return 1 }
        return value
    }
}

/// Which two computers work together, and which one needs the update (rule book §19.5). Pure.
public enum SuperDropCompatibility: Equatable, Sendable {
    /// They share a protocol number; this one is the highest they share.
    case works(version: Int)
    /// No number in common and the other computer's highest is **below** this one's (or not above it): the other computer needs the update.
    case peerNeedsUpdate
    /// No number in common and the other computer's highest is **above** this one's: this computer needs the update.
    case thisNeedsUpdate

    public static func decide(mine: [Int], peer: [Int]) -> SuperDropCompatibility {
        let common = Set(mine).intersection(peer)
        if let best = common.max() { return .works(version: best) }
        guard let theirs = peer.max(), let ours = mine.max() else { return .peerNeedsUpdate }
        return theirs > ours ? .thisNeedsUpdate : .peerNeedsUpdate
    }

    /// From a TXT record: the other computer speaks every number from `oldest` (absent / bad = 1) to `newest` (`v`).
    public static func decide(mine: [Int], newest: Int, oldest: Int?) -> SuperDropCompatibility {
        let low = SuperDropAppVersion.oldest(oldest, newest: newest)
        return decide(mine: mine, peer: Array(low...newest))
    }

    public var works: Bool { if case .works = self { true } else { false } }
}

/// What this app has learned about a computer it cannot talk to (NB12): the verdict and the version it said, when it said one.
public struct SuperDropIncompatibility: Equatable, Sendable {
    public var verdict: SuperDropCompatibility
    public var appVersion: String?

    public init(verdict: SuperDropCompatibility, appVersion: String? = nil) {
        self.verdict = verdict
        self.appVersion = appVersion
    }

    /// "Needs an update" / "Newer version of Super Explorer": the line under the node (rule book §19.6).
    public var subtitle: String {
        switch verdict {
        case .thisNeedsUpdate: String(localized: "Newer version of Super Explorer")
        default: String(localized: "Needs an update")
        }
    }

    /// Why Send Files… is dimmed (rule book §19.6). `name` is the other computer's name.
    public func reason(name: String) -> String {
        switch verdict {
        case .thisNeedsUpdate: String(localized: "This Mac needs an update to work with \(name).")
        default:
            if let appVersion {
                String(localized: "\(name) has Super Explorer \(appVersion), which can’t work with this one. It needs an update.")
            } else {
                String(localized: "\(name) has an older version of Super Explorer, which can’t work with this one. It needs an update.")
            }
        }
    }

    public var thisNeedsUpdate: Bool { verdict == .thisNeedsUpdate }
}
