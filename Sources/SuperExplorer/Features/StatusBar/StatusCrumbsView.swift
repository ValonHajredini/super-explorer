import AppKit
import SuperExplorerCore
import SwiftUI

/// The centre of the bar: where the one selected item lives, "Macintosh HD › Users › me › Projects › notes.md". Every folder is a
/// button that opens it (the folder you came from stays selected, as Up does); the item itself is plain text. When the room runs
/// out the path shortens from the LEFT — "… › Projects › notes.md" — the "…" being a menu of the folders it swallowed; the folder
/// the item is in and the item itself always stay.
struct StatusCrumbsView: View {
    let context: WindowContext

    var body: some View {
        let pane = context.model.activePane
        if let target = StatusBarModel.model(for: context).crumbTarget(pane) {
            let boot = VolumesStore.shared.volumes.first { $0.kind == .boot }?.name ?? String(localized: "Macintosh HD")
            StatusCrumbsRow(
                context: context, paneID: pane.id, target: target,
                folders: Crumbs.folders(of: target.parentFolder, rootName: boot)
            )
            // a new path is measured afresh (its crumbs are other views with other widths)
            .id(target)
        }
    }
}

private struct StatusCrumbsRow: View {
    let context: WindowContext
    let paneID: PaneID
    let target: URL
    let folders: [Crumb]

    private static let space = "status.crumbs"
    /// Space between two items; the chevron after a folder is part of the item.
    private static let gap: CGFloat = 0

    /// Natural width of every item (key = its index, the item's own name last; `ellipsisKey` = the "…" item), from the hidden copy.
    @State private var widths: [Int: CGFloat] = [:]
    @State private var available: CGFloat = 0
    private static let ellipsisKey = -1

    var body: some View {
        let hidden = hiddenCount
        HStack(spacing: 8) {
            Divider().frame(height: 12)
            // what the divider leaves; the path is an overlay, so its own width never decides this one
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 1)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { available = $0 }
                .overlay(alignment: .leading) {
                    row(hidden: hidden, measuring: false)
                        // not before it has been measured: a first frame at the wrong width would flash
                        .opacity(isMeasured ? 1 : 0)
                }
                .clipped()
        }
        .coordinateSpace(name: Self.space)
        .background(alignment: .leading) { measuringCopy }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Path of the selected item"))
        .accessibilityIdentifier("status.crumbs")
    }

    // MARK: fitting

    private var isMeasured: Bool { widths.count == folders.count + 2 && available > 0 }

    /// How many leading folders sit behind the "…" (`CrumbFit`, Core).
    private var hiddenCount: Int {
        guard isMeasured else { return 0 }
        let items = (0...folders.count).map { widths[$0] ?? 0 }
        return CrumbFit.hiddenCount(widths: items, available: available, gap: Self.gap, ellipsis: widths[Self.ellipsisKey] ?? 0)
    }

    /// Every item at natural width where nobody sees it: what the real row's items measure.
    private var measuringCopy: some View {
        HStack(spacing: Self.gap) {
            ellipsisItem(upTo: 0).fixedSize().measure(Self.ellipsisKey, in: $widths)
            ForEach(Array(folders.indices), id: \.self) { index in
                folderItem(index, measuring: true).fixedSize().measure(index, in: $widths)
            }
            nameItem.fixedSize().measure(folders.count, in: $widths)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: the row

    private func row(hidden: Int, measuring: Bool) -> some View {
        HStack(spacing: Self.gap) {
            if hidden > 0 { ellipsisItem(upTo: hidden) }
            ForEach(hidden..<folders.count, id: \.self) { folderItem($0, measuring: false) }
            nameItem
        }
    }

    private func folderItem(_ index: Int, measuring: Bool) -> some View {
        HStack(spacing: 0) {
            // Finder's path bar: the folder's own icon, then its name
            Button { open(index) } label: { Self.crumbLabel(folders[index].label, path: folders[index].url.path) }
                .buttonStyle(.accessoryBar)
                .lineLimit(1)
                .help(folders[index].url.path)
                .accessibilityIdentifier("status.crumb:\(folders[index].url.path)")
                .reportFrame(of: folders[index].url.path, in: context, space: Self.space, enabled: !measuring)
            separator
        }
    }

    private var nameItem: some View {
        Label {
            Text(target.lastPathComponent)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        } icon: {
            Self.icon(target.path)
        }
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 6)
            .help(target.path)
            .accessibilityIdentifier("status.crumbs.name")
    }

    /// The icon Finder shows for this folder or file (the disk for the volume, a package's own icon), at the size of the bar's text.
    private static func icon(_ path: String) -> some View {
        Image(nsImage: AppServices.shared.icons.pathIcon(path, size: 14)).accessibilityHidden(true)
    }

    private static func crumbLabel(_ title: String, path: String) -> some View {
        Label { Text(title) } icon: { icon(path) }
            .labelStyle(.titleAndIcon)
            .font(.subheadline)
    }

    private var separator: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    /// "…" and its separator: the folders behind it, nearest first — the order of Finder's title-bar menu.
    private func ellipsisItem(upTo hidden: Int) -> some View {
        HStack(spacing: 0) {
            Menu {
                ForEach(Array(folders[0..<hidden].enumerated().reversed()), id: \.element.url) { index, crumb in
                    Button { open(index) } label: { Self.crumbLabel(crumb.label, path: crumb.url.path) }
                }
            } label: {
                Text("…").font(.subheadline)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.horizontal, 4)
            .help(String(localized: "Show collapsed folders"))
            .accessibilityLabel(String(localized: "Show collapsed folders"))
            .accessibilityIdentifier("status.crumbs.collapsed")
            separator
        }
    }

    /// Open folder `index` of the path in the active pane, the folder below it selected.
    private func open(_ index: Int) {
        let next = index + 1 < folders.count ? folders[index + 1].url : target
        context.model.navigate(paneID, to: folders[index].url, select: [next])
        (context.window?.contentViewController as? MainSplitViewController)?.focusActivePane()
    }
}

private extension View {
    /// Writes this view's width into `widths[key]` whenever it changes.
    func measure(_ key: Int, in widths: Binding<[Int: CGFloat]>) -> some View {
        onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { widths.wrappedValue[key] = $0 }
    }

    /// e2e only: tell the model where this crumb button is (the driver cannot read a SwiftUI button's frame, so a test clicks by point).
    @ViewBuilder func reportFrame(of path: String, in context: WindowContext, space: String, enabled: Bool) -> some View {
        if enabled, AppServices.shared.environment.isE2E {
            onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(space)) }) { frame in
                StatusBarModel.model(for: context).crumbFrames[path] = frame
            }
            .onDisappear { StatusBarModel.model(for: context).crumbFrames[path] = nil }
        } else {
            self
        }
    }
}
