import AppKit
import SuperExplorerCore
import SwiftUI
import UniformTypeIdentifiers

/// "Groups in <folder>": the strip above a pane's list (a `paneTops` contribution). One tile per group of the folder the pane is in —
/// the group's colour, its name, how many folders it holds — and a dashed "New Group" tile. Click a tile and the group opens in a system
/// popover (`GroupPopoverView`). The strip is out of the way (hidden, no height) while the folder has no group, while a search shows
/// its results instead of the folder, and in a pane that lists no folder.
final class GroupsStripView: NSView {
    private let context: PaneContext
    private let host: NSHostingView<GroupsStripRow>
    private var loop: ObservationLoop?
    private var subscription: DirectoryListing.Subscription?
    private var watchedFolder: URL?

    init(context: PaneContext) {
        self.context = context
        host = NSHostingView(rootView: GroupsStripRow(context: context))
        super.init(frame: .zero)
        host.translatesAutoresizingMaskIntoConstraints = false
        host.sizingOptions = [.intrinsicContentSize]
        // the width is the pane's, whatever the tiles need: only the height is the row's own
        host.setContentHuggingPriority(.init(1), for: .horizontal)
        host.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        addSubview(host)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        // the pane runs under the toolbar: the strip starts where the toolbar ends (the safe area), as the search scope bar does
        let guide = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: guide.topAnchor),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.bottomAnchor.constraint(equalTo: separator.topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(false)
        setAccessibilityIdentifier("groups.strip")
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    deinit { MainActor.assumeIsolated { subscription?.cancel() } }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    /// A pane's stack of strips lays its views out by their own width; this one is as wide as the pane.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let superview else { return }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: superview.leadingAnchor),
            trailingAnchor.constraint(equalTo: superview.trailingAnchor),
        ])
    }

    private func update() {
        guard let pane = context.model.pane(context.paneID) else { return }
        let shown = GroupsActions.visibleCount(in: pane) > 0
        if isHidden == shown { isHidden = !shown }
        // while the strip shows, the folder's listing tells when a folder of a group was renamed, moved or deleted behind our back
        // (the Finder, a shell): then every folder is looked up again. Nothing is watched while no group is on screen.
        let folder: URL? = shown ? pane.path : nil
        guard folder != watchedFolder else { return }
        watchedFolder = folder
        subscription?.cancel()
        subscription = nil
        guard let folder else { return }
        var first = true
        subscription = AppServices.shared.directories.listing(for: folder).subscribe {
            if first {
                first = false
                return
            }
            Task { await GroupsStore.shared.refresh(in: folder.path) }
        }
    }
}

// MARK: - the row

struct GroupsStripRow: View {
    let context: PaneContext

    var body: some View {
        let pane = context.pane
        let groups = GroupsStore.shared.book.groups(in: pane.path.path)
        let title = PathUtil.folderTitle(pane.path, rootName: String(localized: "Macintosh HD"))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(String(localized: "Groups in \(title)"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("groups.strip-title")
                Spacer(minLength: 0)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(groups) { group in
                        GroupTile(group: group, context: context)
                    }
                    NewGroupTile(context: context)
                }
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - a group's tile

private enum TileMetrics {
    static let width: CGFloat = 88
    static let box: CGFloat = 48
}

struct GroupTile: View {
    let group: FolderGroup
    let context: PaneContext
    @State private var hovering = false
    /// Whether the popover is up. It follows what the window state says (a tile click, the sidebar, a new group) — a beat late, so
    /// a tile that has only just appeared (the strip was hidden in the folder we came from) is on screen when the popover asks for it.
    @State private var presented = false

    var body: some View {
        let state = GroupsWindowState.state(for: context.window)
        let wanted = state.isOpen(group.id, in: context.paneID)
        Button {
            if wanted { state.close() } else { state.open(group.id, in: context.paneID) }
        } label: {
            VStack(spacing: 3) {
                GroupGlyph(group: group)
                    .frame(width: TileMetrics.box, height: TileMetrics.box)
                Text(group.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(GroupText.folderCount(group.folders.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: TileMetrics.width)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering ? Color.primary.opacity(0.06) : .clear))
            // a drag that this group takes is over the tile (D2): the selection's look, as a folder under a drag in the grid
            .background {
                if GroupDropHighlight.shared.tile == group.id {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .selectedContentBackgroundColor).opacity(0.35))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .takesGroupDrops(group, in: context)
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            GroupPopoverView(groupID: group.id, context: context)
        }
        .onChange(of: wanted, initial: true) { _, now in
            guard now != presented else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(now ? 120 : 0))
                if GroupsWindowState.state(for: context.window).isOpen(group.id, in: context.paneID) == now { presented = now }
            }
        }
        .onChange(of: presented) { _, now in
            // dismissed by the system (a click outside, Esc): the window state follows
            if !now, state.isOpen(group.id, in: context.paneID) { state.close() }
        }
        .contextMenu {
            Button(String(localized: "Open Group")) { state.open(group.id, in: context.paneID) }
            Button(String(localized: "Rename…")) { state.open(group.id, in: context.paneID, rename: true) }
            Divider()
            Button(String(localized: "Ungroup"), role: .destructive) { GroupsStore.shared.ungroup(group.id) }
        }
        .help(String(localized: "Open the group \u{201C}\(group.name)\u{201D}"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "\(group.name), group, \(GroupText.folderCount(group.folders.count))")))
        .accessibilityHint(Text(String(localized: "Opens the group")))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("groups.tile:\(group.id)")
        .accessibilityAction(named: Text(String(localized: "Rename"))) { state.open(group.id, in: context.paneID, rename: true) }
        .accessibilityAction(named: Text(String(localized: "Ungroup"))) { GroupsStore.shared.ungroup(group.id) }
    }
}

/// The picture of a group: its folders as small folders in the group's colour (up to four, as the artboard draws them) on a
/// quiet rounded square — an empty slot is an outline.
struct GroupGlyph: View {
    let group: FolderGroup

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary)
            // the four folders sit well inside the square: room all round, not a grid that fills it
            Grid(horizontalSpacing: 7, verticalSpacing: 5) {
                GridRow { slot(0); slot(1) }
                GridRow { slot(2); slot(3) }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func slot(_ index: Int) -> some View {
        if index < group.folders.count {
            Image(systemName: "folder.fill")
                .font(.system(size: 12))
                .foregroundStyle(group.color.color)
        } else {
            Image(systemName: "folder")
                .font(.system(size: 12))
                .foregroundStyle(.quaternary)
        }
    }
}

// MARK: - the dashed tile

struct NewGroupTile: View {
    let context: PaneContext
    @State private var hovering = false

    var body: some View {
        Button {
            let ctx = context.window.commandContext(paneID: context.paneID)
            GroupsActions.newGroup(ctx, allowEmpty: true)
        } label: {
            VStack(spacing: 3) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .foregroundStyle(.tertiary)
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(width: TileMetrics.box, height: TileMetrics.box)
                Text(String(localized: "New Group"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(" ").font(.caption)
            }
            .frame(width: TileMetrics.width)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering ? Color.primary.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(String(localized: "Make a group from the selected folders — or drop a folder on another with ⌥⌘ held"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "New Group")))
        .accessibilityHint(Text(String(localized: "Makes a group from the selected folders")))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("groups.new-tile")
    }
}
