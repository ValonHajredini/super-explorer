import AppKit
import SuperExplorerCore

/// The label / value lines the window shows, built once here so the view and the test driver read the same words.
struct GetInfoRow: Identifiable, Equatable {
    let id: String
    let title: String
    var value: String
    /// The smaller line under the value ("192 KB on disk").
    var secondary: String?
    /// The value is a button that goes to the item (Where).
    var isLink = false
}

extension GetInfoModel {
    private var home: URL { services.environment.home }

    /// General, as Finder lists it. For several items: what they have in common.
    var generalRows: [GetInfoRow] {
        if let facts { return singleRows(facts) }
        guard let summary else { return [] }
        var rows: [GetInfoRow] = []
        if !summary.kinds.isEmpty { rows.append(GetInfoRow(id: "kind", title: String(localized: "Kind"), value: summary.kinds)) }
        if let size = sizeText { rows.append(GetInfoRow(id: "size", title: String(localized: "Size"), value: size.primary, secondary: size.secondary)) }
        if let parent = summary.parent {
            rows.append(
                GetInfoRow(
                    id: "where", title: String(localized: "Where"), value: GetInfoFormat.displayPath(parent, home: home), isLink: true))
        } else {
            rows.append(GetInfoRow(id: "where", title: String(localized: "Where"), value: String(localized: "Several locations")))
        }
        return rows
    }

    private func singleRows(_ facts: GetInfoFacts) -> [GetInfoRow] {
        var rows = [GetInfoRow(id: "kind", title: String(localized: "Kind"), value: facts.kind)]
        if let version = facts.version, !version.isEmpty {
            rows.append(GetInfoRow(id: "version", title: String(localized: "Version"), value: version))
        }
        if let size = sizeText {
            rows.append(GetInfoRow(id: "size", title: String(localized: "Size"), value: size.primary, secondary: size.secondary))
        }
        if facts.url.path == "/" {
            rows.append(GetInfoRow(id: "where", title: String(localized: "Where"), value: facts.volumeName ?? "/"))
        } else {
            rows.append(
                GetInfoRow(
                    id: "where", title: String(localized: "Where"), value: GetInfoFormat.displayPath(facts.url.parentFolder, home: home),
                    isLink: true))
        }
        if facts.isSymlink, let destination = facts.linkDestination {
            rows.append(GetInfoRow(id: "original", title: String(localized: "Original"), value: destination))
        }
        rows.append(GetInfoRow(id: "created", title: String(localized: "Created"), value: GetInfoFormat.dateRow(facts.created)))
        rows.append(GetInfoRow(id: "modified", title: String(localized: "Modified"), value: GetInfoFormat.dateRow(facts.modified)))
        rows.append(
            GetInfoRow(
                id: "last-opened", title: String(localized: "Last opened"),
                value: GetInfoFormat.dateRow(metadataLoaded ? metadata.lastOpened : nil)))
        if GetInfoSeams.shared.tagsRow == nil, !facts.tagNames.isEmpty {
            rows.append(GetInfoRow(id: "tags", title: String(localized: "Tags"), value: facts.tagNames.joined(separator: ", ")))
        }
        return rows
    }

    var moreInfoRows: [GetInfoRow] {
        GetInfoMoreInfo.lines(for: metadata).map { GetInfoRow(id: $0.id, title: $0.title, value: $0.value) }
    }

    /// The three lines of Sharing & Permissions.
    var permissionRows: [GetInfoPermissionRow] {
        guard let facts else { return [] }
        // e2e screenshots must not show the developer's account name: `SE_GETINFO_MASK_NAMES=1` (honoured only with `SE_E2E=1`)
        let mask = services.environment.isE2E && ProcessInfo.processInfo.environment["SE_GETINFO_MASK_NAMES"] == "1"
        return GetInfoPermissions.rows(
            mode: facts.mode, ownerID: facts.ownerID, ownerName: mask ? "demo" : facts.ownerName, groupID: facts.groupID,
            groupName: mask ? "staff" : facts.groupName, user: user)
    }

    /// "You can read and write" — what the person can do with it.
    var youCanLine: String {
        guard let facts else { return "" }
        return GetInfoPermissions.access(of: user, ownerID: facts.ownerID, groupID: facts.groupID, mode: facts.mode).youCanLine
    }

    // MARK: the header

    var headerName: String {
        if let facts { return facts.name }
        if targets.count > 1 { return GetInfoFormat.summaryTitle(count: targets.count) }
        return targets.first?.lastPathComponent ?? ""
    }

    /// "PDF document — 184 KB" (one item), "3 folders, 2 files …" (several).
    var headerLine1: String {
        if let facts { return GetInfoFormat.headerKindAndSize(kind: facts.kind, size: headerSize) }
        guard summary != nil, case .done = sizeState, let text = sizeText else { return "" }
        return text.primary
    }

    var headerLine2: String? {
        guard let facts else { return nil }
        return GetInfoFormat.headerModified(facts.modified)
    }

    /// The urls whose icons the header stacks.
    var headerIconURLs: [URL] {
        if let facts { return [facts.url] }
        return summary?.iconURLs ?? []
    }

    /// The text Where's button goes to: the folder that holds the item (or the items).
    var whereFolder: URL? {
        if let facts { return facts.url.path == "/" ? nil : facts.url.parentFolder }
        return summary?.parent
    }

    /// Where ▸ click: the browser shows the item's folder with the item selected (the Finder's reveal; `activateFileViewerSelecting`
    /// would open another app's window and does nothing under e2e).
    func revealInBrowser() {
        guard let folder = whereFolder, let controller = services.windows.focused else { return }
        let model = controller.context.model
        model.navigate(model.activePane.id, to: folder, select: isSummary ? targets : [facts?.url].compactMap { $0 })
        controller.window?.makeKeyAndOrderFront(nil)
    }
}
