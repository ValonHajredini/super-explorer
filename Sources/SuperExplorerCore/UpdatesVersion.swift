import Foundation

/// A version number as the releases name it (X19): `v0.9.10`, `1.2`, `2.0.0-beta.1`. Compared the way people count — 0.9.10 is higher
/// than 0.9.9, a missing part is 0 (`1.2` = `1.2.0`), and a pre-release (`1.0.0-beta.1`) is LOWER than the plain version it leads to.
public struct AppVersion: Sendable, Comparable, Hashable, CustomStringConvertible {
    /// The numeric parts, as written (`[0, 9, 10]`).
    public let numbers: [Int]
    /// What follows the first `-` (`beta.1`), `nil` for a plain version. `+build` metadata is dropped: it never counts in a comparison.
    public let preRelease: String?

    /// `nil` for anything that is not a version: empty, `dev`, `1.x`, `1..2`, a negative or absurdly long number.
    public init?(_ text: String) {
        var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if let first = rest.first, first == "v" || first == "V" { rest = rest.dropFirst() }
        if let plus = rest.firstIndex(of: "+") { rest = rest[..<plus] }
        var suffix: String?
        if let dash = rest.firstIndex(of: "-") {
            let tail = rest[rest.index(after: dash)...]
            suffix = tail.isEmpty ? nil : String(tail)
            rest = rest[..<dash]
        }
        let parts = rest.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 6 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 9, part.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(part) else { return nil }
            numbers.append(number)
        }
        self.numbers = numbers
        self.preRelease = suffix
    }

    /// The numbers without trailing zeros (`1.2.0` and `1.2` read the same).
    private var significant: [Int] {
        var result = numbers
        while result.count > 1, result.last == 0 { result.removeLast() }
        return result
    }

    public var description: String { numbers.map(String.init).joined(separator: ".") + (preRelease.map { "-" + $0 } ?? "") }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(significant)
        hasher.combine(preRelease)
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.numbers.count, rhs.numbers.count)
        for index in 0..<count {
            let a = index < lhs.numbers.count ? lhs.numbers[index] : 0
            let b = index < rhs.numbers.count ? rhs.numbers[index] : 0
            if a != b { return a < b }
        }
        switch (lhs.preRelease, rhs.preRelease) {
        case (nil, nil): return false
        case (_?, nil): return true  // 1.0.0-beta is before 1.0.0
        case (nil, _?): return false
        case (let a?, let b?): return comparePreRelease(a, b) < 0
        }
    }

    /// Semantic-versioning order of the dot-separated pre-release identifiers: numbers by value and before words, words by letters,
    /// and a shorter list before a longer one that starts the same.
    private static func comparePreRelease(_ a: String, _ b: String) -> Int {
        let left = a.split(separator: ".", omittingEmptySubsequences: false)
        let right = b.split(separator: ".", omittingEmptySubsequences: false)
        for (x, y) in zip(left, right) {
            let nx = Int(x), ny = Int(y)
            switch (nx, ny) {
            case (let p?, let q?): if p != q { return p < q ? -1 : 1 }
            case (_?, nil): return -1
            case (nil, _?): return 1
            case (nil, nil): if x != y { return x < y ? -1 : 1 }
            }
        }
        return left.count == right.count ? 0 : (left.count < right.count ? -1 : 1)
    }
}
