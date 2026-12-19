import Foundation

/// Reads what a Mac keeps about one item (NB5b, rule book §12.2): dates, permission bits, the hidden and locked flags and every extended
/// attribute that is not on the deny list. **Blocking** — the walker calls it off the main thread. Nothing is followed (`lstat`, `XATTR_NOFOLLOW`).
public enum SuperDropMacReader {
    public static let ufHidden: UInt32 = 0x8000
    public static let ufImmutable: UInt32 = 0x2

    /// The default mode of an entry: what the receiver gives one that says nothing (files `0644`, folders `0755`).
    public static func defaultMode(isFolder: Bool) -> Int { isFolder ? 0o755 : 0o644 }

    /// `path`'s Mac data. `info` is its `lstat`. Attributes that are too big for the line are left out (a value over `maxBigValue`, the 65th name…).
    public static func read(path: String, info: stat, isFolder: Bool, basicsOnly: Bool = false) -> SuperDropMacData {
        var mac = SuperDropMacData(
            created: SuperDropMacTime.milliseconds(info.st_birthtimespec), modified: SuperDropMacTime.milliseconds(info.st_mtimespec))
        let mode = Int(info.st_mode) & 0o777
        if mode != defaultMode(isFolder: isFolder) { mac.mode = mode }
        var flags = 0
        if info.st_flags & ufHidden != 0 { flags |= SuperDropMacData.flagHidden }
        if info.st_flags & ufImmutable != 0 { flags |= SuperDropMacData.flagLocked }
        mac.flags = flags
        if basicsOnly { mac.mode = nil; return mac }
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return mac }
        var names = [CChar](repeating: 0, count: size)
        guard listxattr(path, &names, size, XATTR_NOFOLLOW) > 0 else { return mac }
        var inline = 0
        var bigTotal: Int64 = 0
        var count = 0
        var start = 0
        var found: [String] = []
        for index in 0..<names.count where names[index] == 0 {
            if index > start { found.append(String(decoding: names[start..<index].map { UInt8(bitPattern: $0) }, as: UTF8.self)) }
            start = index + 1
        }
        found.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        for name in found {
            if SuperDropMacRules.isDenied(name) || !SuperDropMacRules.isValidName(name) { continue }
            if count >= SuperDropMacRules.maxAttributes { break }
            let length = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard length >= 0 else { continue }
            if length <= SuperDropMacRules.maxInlineValue, inline + name.utf8.count + length <= SuperDropMacRules.maxInlineTotal {
                var value = [UInt8](repeating: 0, count: max(length, 1))
                let got = getxattr(path, name, &value, length, 0, XATTR_NOFOLLOW)
                guard got == length else { continue }
                inline += name.utf8.count + length
                count += 1
                mac.attributes.append(.init(name: name, value: Data(value.prefix(length))))
            } else if !isFolder, length > 0, Int64(length) <= SuperDropMacRules.maxBigValue,
                mac.big.count < SuperDropMacRules.maxBigAttributes, bigTotal + Int64(length) <= SuperDropMacRules.maxBigPerEntry
            {
                bigTotal += Int64(length)
                count += 1
                mac.big.append(.init(name: name, size: Int64(length)))
            }
        }
        return mac
    }

    /// The whole value of attribute `name` of `path`, for sending a big one; `nil` when it changed size since it was listed (the source moved on).
    public static func readBig(path: String, name: String, expected: Int64) -> Data? {
        guard expected > 0, expected <= SuperDropMacRules.maxBigValue else { return nil }
        let length = Int(expected)
        var buffer = [UInt8](repeating: 0, count: length)
        let got = getxattr(path, name, &buffer, length, 0, XATTR_NOFOLLOW)
        guard got == length else { return nil }
        // a value that grew is not the one that was listed
        let now = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard now == length else { return nil }
        return Data(buffer)
    }
}

extension SuperDropMacReader {
    /// What the e2e's Windows stand-in knows about an item (rule book §12.8): the dates and the hidden / locked flags it holds itself, and — from the one
    /// attribute that stands for the NTFS stream — everything it kept as it came. Nothing else Mac-only is read.
    public static func readStandIn(path: String, info: stat, isFolder: Bool) -> (mac: SuperDropMacData, values: [String: Data], link: String?) {
        var mac = read(path: path, info: info, isFolder: isFolder, basicsOnly: true)
        let size = getxattr(path, SuperDropMacStream.standInAttribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size <= 400 * 1024 * 1024 else { return (mac, [:], nil) }
        var buffer = [UInt8](repeating: 0, count: size)
        guard getxattr(path, SuperDropMacStream.standInAttribute, &buffer, size, 0, XATTR_NOFOLLOW) == size,
            let stream = SuperDropMacStream.decode(Data(buffer))
        else { return (mac, [:], nil) }
        mac.mode = stream.mac.mode
        mac.attributes = stream.mac.attributes
        mac.big = isFolder ? [] : stream.mac.big
        mac.macName = stream.mac.macName
        return (mac, stream.values, stream.link)
    }
}
