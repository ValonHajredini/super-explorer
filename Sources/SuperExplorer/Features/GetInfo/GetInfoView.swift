import AppKit
import Observation
import SuperExplorerCore
import SwiftUI

/// Which sections the person has opened or closed — one answer for every Get Info window and the Inspector (Finder remembers it
/// too), kept in the `get-info` settings namespace.
@Observable
final class GetInfoSectionStore {
    static let shared = GetInfoSectionStore()
    static let namespace = "get-info"

    private(set) var state: GetInfoSectionState

    private init() {
        state = AppServices.shared.settings.get(Self.namespace, fallback: GetInfoSectionState())
    }

    func isOpen(_ section: GetInfoSection) -> Bool { state.isOpen(section) }

    func set(_ section: GetInfoSection, open: Bool) {
        state.set(section, open: open)
        try? AppServices.shared.settings.set(Self.namespace, state)
    }
}

/// The content of a Get Info window (and of the Inspector): a header, then Finder's sections as stock disclosure groups.
struct GetInfoView: View {
    @Bindable var model: GetInfoModel
    var sections = GetInfoSectionStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if model.isGone {
                    GetInfoGoneView(name: model.headerName)
                } else if model.hasLoaded {
                    GetInfoHeader(model: model)
                    ForEach(model.shownSections, id: \.self) { section in
                        GetInfoSectionView(
                            section: section,
                            isOpen: Binding(get: { sections.isOpen(section) }, set: { sections.set(section, open: $0) })
                        ) {
                            GetInfoSectionContent(section: section, model: model)
                        }
                    }
                } else if model.targets.isEmpty {
                    Text("Nothing to show").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                GeometryReader { proxy in Color.clear.preference(key: GetInfoContentHeightKey.self, value: proxy.size.height) }
            )
        }
        .onPreferenceChange(GetInfoContentHeightKey.self) { model.contentHeightChanged($0) }
        .frame(minWidth: GetInfoMetrics.width, maxWidth: GetInfoMetrics.width)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("get-info.content")
    }
}

/// How tall the content is, so the window can grow to fit it (Finder's Get Info window opens as tall as its sections).
struct GetInfoContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

enum GetInfoMetrics {
    static let width: CGFloat = 320
    static let labelWidth: CGFloat = 86
    static let iconSize: CGFloat = 64
}

struct GetInfoGoneView: View {
    let name: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "questionmark.folder").font(.system(size: 40)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("“\(name)” is no longer there.").multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
        .accessibilityIdentifier("get-info.gone")
    }
}

// MARK: header

struct GetInfoHeader: View {
    let model: GetInfoModel

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            GetInfoIcon(urls: model.headerIconURLs)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.headerName)
                    .font(.headline)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("get-info.header.name")
                Text(model.headerLine1)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("get-info.header.line1")
                if let line2 = model.headerLine2 {
                    Text(line2)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("get-info.header.line2")
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("get-info.header")
    }
}

/// The big icon: the item's own icon, or a small stack of the first items' icons for several.
struct GetInfoIcon: View {
    let urls: [URL]

    var body: some View {
        ZStack {
            ForEach(Array(urls.prefix(3).enumerated().reversed()), id: \.offset) { index, url in
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: GetInfoMetrics.iconSize - CGFloat(index) * 8, height: GetInfoMetrics.iconSize - CGFloat(index) * 8)
                    .offset(x: CGFloat(index) * 6, y: CGFloat(index) * -6)
            }
        }
        .frame(width: GetInfoMetrics.iconSize + 8, height: GetInfoMetrics.iconSize, alignment: .bottomLeading)
        .accessibilityHidden(true)
    }
}

// MARK: a section

/// A section with Finder's disclosure triangle: the stock `DisclosureGroup`, which draws AppKit's own triangle, takes Space and
/// the arrow keys, and tells VoiceOver "expanded" / "collapsed". The title opens the section too, as in Finder.
struct GetInfoSectionView<Content: View>: View {
    let section: GetInfoSection
    @Binding var isOpen: Bool
    @ViewBuilder var content: Content

    var body: some View {
        // no identifier on the group: SwiftUI would stamp it on every row inside. The triangle is found by its label (the title).
        DisclosureGroup(isExpanded: $isOpen) {
            content.padding(.top, 6).padding(.leading, 2)
        } label: {
            Text(section.title)
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { isOpen.toggle() }
        }
    }
}

struct GetInfoSectionContent: View {
    let section: GetInfoSection
    let model: GetInfoModel

    var body: some View {
        switch section {
        case .general: GetInfoGeneral(model: model)
        case .moreInfo: GetInfoRows(rows: model.moreInfoRows, model: model)
        case .nameAndExtension: GetInfoNameSection(model: model)
        case .comments: GetInfoCommentSection(model: model)
        case .openWith: GetInfoOpenWithSection(model: model)
        case .preview: GetInfoPreviewSection(model: model)
        case .permissions: GetInfoPermissionsSection(model: model)
        }
    }
}

// MARK: rows

/// Label (right-aligned, secondary) and value, the way Finder sets its lines.
struct GetInfoRows: View {
    let rows: [GetInfoRow]
    let model: GetInfoModel

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(rows) { row in
                GetInfoRowView(row: row) { model.revealInBrowser() }
            }
        }
    }
}

struct GetInfoRowView: View {
    let row: GetInfoRow
    var reveal: () -> Void = {}

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(row.title + ":")
                .foregroundStyle(.secondary)
                .frame(width: GetInfoMetrics.labelWidth, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                if row.isLink {
                    Button(action: reveal) {
                        Text(row.value).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.link)
                    .help(String(localized: "Show in the folder"))
                    .accessibilityLabel(String(localized: "\(row.title): \(row.value)"))
                    .accessibilityHint(String(localized: "Shows the item in its folder"))
                    .accessibilityIdentifier("get-info.row.\(row.id)")
                } else {
                    Text(row.value)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        // its own accessibility element: a selectable Text that is only given a label recurses in SwiftUI's accessibility
                        // when the app is built for macOS 15 (the stack overflows while VoiceOver, or a test, reads the window)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(String(localized: "\(row.title): \(row.value)"))
                        .accessibilityIdentifier("get-info.row.\(row.id)")
                }
                if let secondary = row.secondary {
                    Text(secondary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("get-info.row.\(row.id).secondary")
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
    }
}

// MARK: General

struct GetInfoGeneral: View {
    let model: GetInfoModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GetInfoRows(rows: model.generalRows, model: model)
            if let facts = model.facts, let tags = GetInfoSeams.shared.tagsRow {
                tags([facts.url])
            }
            if let facts = model.facts {
                HStack(spacing: 8) {
                    Color.clear.frame(width: GetInfoMetrics.labelWidth, height: 1)
                    Toggle(
                        "Locked",
                        isOn: Binding(get: { facts.isLocked }, set: { model.setLocked($0) })
                    )
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .disabled(!model.canChangeLock)
                    .accessibilityIdentifier("get-info.locked")
                }
            }
            GetInfoErrorLine(model: model, section: .general)
        }
    }
}

/// Why the last edit of this section did not happen — only under the section the edit belongs to.
struct GetInfoErrorLine: View {
    let model: GetInfoModel
    let section: GetInfoSection

    var body: some View {
        if let text = model.editError, model.editErrorSection == section {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("get-info.error")
        }
    }
}

// MARK: Name & Extension

struct GetInfoNameSection: View {
    @Bindable var model: GetInfoModel
    enum Field { case name }
    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Name", text: $model.nameDraft)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .name)
                .onSubmit { model.commitName() }
                .onExitCommand { model.cancelNameEdit(); focus = nil }
                .onChange(of: focus) { old, new in
                    if new == .name { model.isEditingName = true }
                    if old == .name, new != .name { model.commitName() }
                }
                .accessibilityLabel(String(localized: "Name"))
                .accessibilityIdentifier("get-info.name-field")
            if let facts = model.facts {
                Toggle(
                    "Hide extension",
                    isOn: Binding(get: { facts.hasHiddenExtension }, set: { model.setHideExtension($0) })
                )
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .disabled(!facts.hasExtension)
                .accessibilityIdentifier("get-info.hide-extension")
            }
            GetInfoErrorLine(model: model, section: .nameAndExtension)
        }
    }
}

// MARK: Comments

struct GetInfoCommentSection: View {
    @Bindable var model: GetInfoModel
    enum Field { case comment }
    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextEditor(text: $model.commentDraft)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(minHeight: 64, maxHeight: 120)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
                .focused($focus, equals: .comment)
                .onChange(of: focus) { old, new in
                    if new == .comment { model.isEditingComment = true }
                    if old == .comment, new != .comment { model.commitComment() }
                }
                .accessibilityLabel(String(localized: "Comments"))
                .accessibilityIdentifier("get-info.comment")
            GetInfoErrorLine(model: model, section: .comments)
        }
    }
}

// MARK: Open with

enum GetInfoOpenWithPicker {
    /// The pop-up's "Other…" line: choosing it opens the panel instead of picking an app.
    static let otherID = "get-info.other-app"
}

struct GetInfoOpenWithSection: View {
    let model: GetInfoModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(
                String(localized: "Open with"),
                selection: Binding(
                    get: { model.currentApp?.id ?? "" },
                    set: { id in
                        if id == GetInfoOpenWithPicker.otherID { model.chooseOtherApp() } else if let app = model.apps.first(where: { $0.id == id }) { model.chooseApp(app) }
                    })
            ) {
                ForEach(model.apps) { app in
                    Text(menuTitle(app)).tag(app.id)
                }
                if !model.apps.isEmpty { Divider() }
                Text(String(localized: "Other…")).tag(GetInfoOpenWithPicker.otherID)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel(String(localized: "Open with"))
            .accessibilityIdentifier("get-info.open-with")

            Text("Use this application to open this document.").font(.caption).foregroundStyle(.secondary)
            Text("Use this application to open all documents like this one.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(String(localized: "Change All…")) { model.askChangeAll() }
                .disabled(model.currentApp == nil)
                .accessibilityIdentifier("get-info.change-all")
            GetInfoErrorLine(model: model, section: .openWith)
        }
    }

    private func menuTitle(_ app: GetInfoModel.OpenWithApp) -> String {
        app.isDefault ? String(localized: "\(app.name) (default)") : app.name
    }
}

// MARK: Preview

struct GetInfoPreviewSection: View {
    let model: GetInfoModel

    var body: some View {
        if let image = model.preview {
            // at most 150 pt tall and as wide as the window leaves (a small picture is blown up to that, like the thumbnail it is)
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 150)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel(String(localized: "Preview of \(model.headerName)"))
                .accessibilityIdentifier("get-info.preview")
        }
    }
}

// MARK: Sharing & Permissions

struct GetInfoPermissionsSection: View {
    let model: GetInfoModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.youCanLine)
                .font(.system(size: 12))
                .accessibilityIdentifier("get-info.you-can")
            VStack(spacing: 0) {
                ForEach(model.permissionRows) { row in
                    GetInfoPermissionLine(row: row, model: model)
                    if row.id != model.permissionRows.last?.id { Divider() }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))

            let canChange = model.canChangePermissions
            HStack(spacing: 6) {
                Image(systemName: canChange ? "lock.open.fill" : "lock.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(canChange ? String(localized: "Unlocked") : String(localized: "Locked"))
                    .accessibilityIdentifier("get-info.lock")
                Text(
                    canChange
                        ? String(localized: "You can change the privileges of your own items.")
                        : String(localized: "These privileges can’t be changed here.")
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("get-info.lock-text")
            }
            GetInfoErrorLine(model: model, section: .permissions)
        }
    }
}

struct GetInfoPermissionLine: View {
    let row: GetInfoPermissionRow
    let model: GetInfoModel

    var body: some View {
        let isFolder = model.facts?.isDirectory ?? false
        HStack {
            Text(row.name).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 8)
            if model.canChangePermissions {
                Picker(
                    String(localized: "\(row.name) privilege"),
                    selection: Binding(get: { row.privilege }, set: { model.setPrivilege($0, for: row.permissionClass) })
                ) {
                    ForEach(GetInfoPrivilege.choices(isFolder: isFolder, current: row.privilege), id: \.self) { privilege in
                        Text(privilege.title(isFolder: isFolder)).tag(privilege)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(String(localized: "\(row.name) privilege"))
                .accessibilityIdentifier("get-info.privilege.\(row.permissionClass.rawValue)")
            } else {
                Text(row.privilege.title(isFolder: isFolder))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(String(localized: "\(row.name): \(row.privilege.title(isFolder: isFolder))"))
                    .accessibilityIdentifier("get-info.privilege.\(row.permissionClass.rawValue)")
            }
        }
        .padding(.vertical, 5)
    }
}
