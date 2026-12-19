import Foundation

/// The rules for what a computer does with a file somebody sends it (NB2, rule book §10).
public enum SuperDropReceiving {
    /// The longest name kept (rule book §11: 255 UTF-8 bytes on a Mac).
    public static let maxNameBytes = SuperDropNameRules.maxComponent

    /// The name a top-level item is written under on this Mac, for a card or a notification to show: **the Mac's receiving rules** (rule book §11.2)
    /// applied to the last `/` component of the text — controls and bidirectional overrides removed, leading dots removed, `File` for nothing, at most 255 bytes.
    /// A `:` stays (Finder shows the file system's `/` as `:`), white space stays.
    public static func safeName(_ raw: String) -> String {
        var text = raw
        if let slash = text.lastIndex(of: "/") { text = String(text[text.index(after: slash)...]) }
        return SuperDropNameRules.mac.component(text, topLevel: true).name
    }

    /// "myfile 2.pdf", "myfile 3.pdf" … (`n` ≥ 1: the n-th name tried; 1 is the name itself). The numbering of rule book §11.7.
    public static func numbered(_ name: String, _ n: Int) -> String { SuperDropNameRules.mac.numbered(name, n, isFolder: false) }

    /// "Photos 2", "Photos 3" … for a folder or a package (its dots are no extension). `n` ≥ 1 as in `numbered`.
    public static func numberedFolder(_ name: String, _ n: Int) -> String { SuperDropNameRules.mac.numbered(name, n, isFolder: true) }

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

    /// The biggest file the volume `folder` is on can hold, as the volume itself says (`volumeMaximumFileSizeKey`: 4 GiB − 1 on FAT32, 16 EiB on APFS). Asked,
    /// never guessed from the name of the format. `nil` when the volume does not say.
    public static func maxFileSize(in folder: URL) -> Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeMaximumFileSizeKey])
        return values?.volumeMaximumFileSize.map { Int64($0) }
    }
}
