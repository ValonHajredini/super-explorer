import Foundation

/// Marks a file as "downloaded from outside" (NB2, rule book §10.4): Gatekeeper and Finder then treat it like a download from the web
/// ("downloaded from the Internet" on first open for an app, the usual check for a document). Windows does the same with the
/// Mark of the Web (`Zone.Identifier`); each system's own way.
public enum SuperDropQuarantine {
    public static let agentName = "Super Explorer"

    /// Set the quarantine properties on `url` (the agent, the type "other download", the time). `false` when the file system refused
    /// (a volume with no extended attributes): the file is saved all the same — it must not be lost for want of a mark.
    @discardableResult
    public static func mark(_ url: URL, now: Date = Date()) -> Bool {
        var values = URLResourceValues()
        values.quarantineProperties = [
            "LSQuarantineAgentName": agentName,
            "LSQuarantineType": "LSQuarantineTypeOtherDownload",
            "LSQuarantineTimeStamp": now,
        ]
        var target = url
        do {
            try target.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    /// The same mark through an open descriptor (`fsetxattr`), for the tree writer: no path, so nothing can be swapped under it.
    /// The value is what the URL route writes: `0081;<seconds since 1970, hex>;<agent>;`.
    @discardableResult
    public static func mark(fd: Int32, now: Date = Date()) -> Bool {
        let value = "0081;" + String(Int(now.timeIntervalSince1970), radix: 16) + ";" + agentName + ";"
        return value.withCString { fsetxattr(fd, "com.apple.quarantine", $0, strlen($0), 0, 0) } == 0
    }

    /// The raw attribute (`com.apple.quarantine`), for a test: `nil` when the file has none.
    public static func attribute(of url: URL) -> String? {
        let size = getxattr(url.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let read = getxattr(url.path, "com.apple.quarantine", &buffer, size, 0, XATTR_NOFOLLOW)
        guard read > 0 else { return nil }
        return String(decoding: buffer.prefix(read), as: UTF8.self)
    }
}
