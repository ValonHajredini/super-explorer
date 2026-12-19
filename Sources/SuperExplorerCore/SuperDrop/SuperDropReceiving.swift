import Foundation

/// The rules for what a computer does with a file somebody sends it (NB2, rule book §10).
public enum SuperDropReceiving {
    /// The longest name kept (leaves room for the number a taken name gets).
    public static let maxNameBytes = 240

    /// The name a received file is saved under: **the minimum every app does** (NB5 adds the full Windows / Mac name rules).
    /// 1. Only the last path component counts: the text is cut at the last `/` or `\` (a sender's folder path never makes a folder).
    /// 2. `:` becomes `-` (Finder shows the file system's `/` as `:`), NUL and the other control characters and the bidirectional overrides
    ///    are removed, white space is trimmed from both ends.
    /// 3. **Leading dots are removed** (no hidden file, no `.se-copy-…` working name, no `..`).
    /// 4. A name that is empty after that becomes `File`.
    /// 5. At most 240 UTF-8 bytes (a taken name gets " 2", " 12"… added and must still fit 255), cut on a character boundary; a short extension (a final `.` and at most 16 bytes) is kept.
    public static func safeName(_ raw: String) -> String {
        var text = raw
        if let slash = text.lastIndex(where: { $0 == "/" || $0 == "\\" }) { text = String(text[text.index(after: slash)...]) }
        text = text.replacingOccurrences(of: ":", with: "-")
        text = SuperDropName.clean(text)
        while text.hasPrefix(".") { text.removeFirst() }
        text = SuperDropName.clean(text)
        if text.isEmpty { return "File" }
        return cut(text, toBytes: maxNameBytes)
    }

    static func cut(_ text: String, toBytes limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var base = text
        var ext = ""
        if let dot = text.lastIndex(of: "."), dot != text.startIndex {
            let candidate = String(text[dot...])
            if candidate.utf8.count <= 17 {
                ext = candidate
                base = String(text[..<dot])
            }
        }
        var scalars = String.UnicodeScalarView()
        var bytes = ext.utf8.count
        for scalar in base.unicodeScalars {
            let size = String(scalar).utf8.count
            if bytes + size > limit { break }
            scalars.append(scalar)
            bytes += size
        }
        let result = String(scalars) + ext
        return result.isEmpty ? "File" : result
    }

    /// "myfile 2.pdf", "myfile 3.pdf" … (`n` ≥ 1: the n-th name tried; 1 is the name itself). The same numbering as every paste.
    public static func numbered(_ name: String, _ n: Int) -> String {
        guard n > 1 else { return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        return ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
    }

    /// "Photos 2", "Photos 3" … for a folder or a package (its dots are no extension). `n` ≥ 1 as in `numbered`.
    public static func numberedFolder(_ name: String, _ n: Int) -> String { n > 1 ? "\(name) \(n)" : name }

    /// Is there room for a file of `size` bytes when `available` bytes are free? A file must leave a little behind it (64 MiB) so
    /// the Mac is not filled to the last byte by a sender.
    public static func hasRoom(size: Int64, available: Int64?) -> Bool {
        guard let available else { return true }  // free space unknown: the write itself will say
        return available - size >= reserveBytes || size == 0
    }

    public static let reserveBytes: Int64 = 64 * 1024 * 1024

    /// How long the question waits for an answer before the receiver closes the line (rule book §9.6).
    public static let answerSeconds = 120
    /// How long a connection has to say hello and offer.
    public static let helloSeconds = 10
    /// How long a transfer that was accepted may stand still (no frame from the sender; on the sender: no piece taken by the network, no
    /// `saved`) before the line is closed. Without it a sender that stops sending after `accept` keeps a connection, a working file and
    /// one of the four places for ever.
    public static let idleSeconds = 60
    /// The most incoming connections open at once; the rest are closed at once.
    public static let maxIncomingConnections = 4
}

extension SuperDropReceiving {
    /// Where received files go: the user's Downloads (under e2e the fixture home's). The app and NB3b's login helper agree on it here.
    public static func downloadsFolder(environment: AppEnvironment) -> URL {
        let folder =
            environment.isE2E
            ? environment.home.appendingPathComponent("Downloads", isDirectory: true)
            : (FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? environment.home.appendingPathComponent("Downloads", isDirectory: true))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The free space of the volume `folder` is on (what "Available for important usage" says).
    public static func freeBytes(in folder: URL) -> Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
