import Foundation

/// The collapsible sections of Finder's Get Info window, top to bottom.
public enum GetInfoSection: String, Sendable, CaseIterable, Codable {
    case general
    case moreInfo = "more-info"
    case nameAndExtension = "name-extension"
    case comments
    case openWith = "open-with"
    case preview
    case permissions

    public var title: String {
        switch self {
        case .general: String(localized: "General")
        case .moreInfo: String(localized: "More Info")
        case .nameAndExtension: String(localized: "Name & Extension")
        case .comments: String(localized: "Comments")
        case .openWith: String(localized: "Open with")
        case .preview: String(localized: "Preview")
        case .permissions: String(localized: "Sharing & Permissions")
        }
    }

    /// Open the first time, as Finder shows a fresh Get Info window (Comments and Open with start closed).
    public var startsOpen: Bool {
        switch self {
        case .comments, .openWith: false
        default: true
        }
    }

    /// The sections a single item shows. More Info and Preview come and go with what the file turns out to have; Open with is for
    /// documents (a folder or an app opens itself); Name & Extension and Comments are not for the startup disk's root.
    public static func shown(for facts: GetInfoFacts, hasMoreInfo: Bool, hasPreview: Bool) -> [GetInfoSection] {
        let isRoot = PathUtil.normalize(facts.url.path) == "/"
        return allCases.filter { section in
            switch section {
            case .general, .permissions: true
            case .moreInfo: hasMoreInfo
            case .nameAndExtension, .comments: !isRoot
            case .openWith: !facts.isDirectory && !facts.isApplication && !facts.isSymlink
            case .preview: hasPreview && !facts.isDirectory
            }
        }
    }

    /// What several items show: one General block that sums them up, and nothing that is about a single file.
    public static let summary: [GetInfoSection] = [.general]
}

/// Which sections the user has opened or closed. One answer for every Get Info window (Finder remembers it too): stored as the
/// sections the user changed from their default, so a section nobody touched follows `startsOpen`.
public struct GetInfoSectionState: Codable, Equatable, Sendable {
    public private(set) var overrides: [String: Bool] = [:]

    public init() {}

    public func isOpen(_ section: GetInfoSection) -> Bool { overrides[section.rawValue] ?? section.startsOpen }

    public mutating func set(_ section: GetInfoSection, open: Bool) {
        if open == section.startsOpen {
            overrides[section.rawValue] = nil
        } else {
            overrides[section.rawValue] = open
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        overrides = (try? container.decodeIfPresent([String: Bool].self, forKey: .overrides)) ?? [:]
    }
}
