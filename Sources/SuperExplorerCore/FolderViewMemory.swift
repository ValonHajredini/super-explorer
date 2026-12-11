import Foundation

/// "This folder is shown as icons / a list / columns", remembered per folder (Finder keeps the same in `.DS_Store`). A value
/// type persisted as settings namespace `folder-views`; the oldest entries go first when it grows past `capacity`.
public struct FolderViewMemory: Codable, Equatable, Sendable {
    public static let namespace = "folder-views"
    public static let capacity = 2000

    /// Folder path → view id.
    public private(set) var modes: [String: String]
    /// Paths, oldest remembered first.
    private var order: [String]

    public init() {
        modes = [:]
        order = []
    }

    public func mode(for folder: URL) -> String? { modes[Self.key(folder)] }

    public var count: Int { modes.count }

    /// Remember `mode` for `folder`. Choosing a folder's view again makes it the newest.
    public mutating func remember(_ mode: String, for folder: URL) {
        let key = Self.key(folder)
        if modes[key] != nil { order.removeAll { $0 == key } }
        modes[key] = mode
        order.append(key)
        while order.count > Self.capacity {
            modes[order.removeFirst()] = nil
        }
    }

    public mutating func forget(_ folder: URL) {
        let key = Self.key(folder)
        modes[key] = nil
        order.removeAll { $0 == key }
    }

    static func key(_ folder: URL) -> String { folder.fileNormalized.path }
}
