import AppKit
import SuperExplorerCore
import SwiftUI
import UniformTypeIdentifiers

/// **The Drop Stack card (DS1)** — the first thing in the sidebar. Empty it is a dashed drop zone; with items it shows a fan of the real
/// icons / thumbnails, the title with the count, "4 items from 3 folders · 2.6 MB", the items (icon, name, the folder they come from, ✕),
/// "Clear", "Move all to…" / "Copy all to…" and "Keep the stack after moving". It is sidebar CONTENT, so it uses system fills and controls
/// only — no glass on top of the sidebar's glass.
///
/// A drop on it collects references (`DropStackDrop`); the fan is the handle the whole stack is dragged out by (`DropStackDragHandle`).
struct DropStackCardView: View {
    let context: WindowContext
    @State private var targeted = false

    var body: some View {
        let store = DropStackStore.shared
        VStack(alignment: .leading, spacing: 8) {
            if store.isEmpty {
                emptyZone
            } else {
                filled(store)
            }
            if let notice = store.notice { noticeLine(notice) }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(targeted ? Color.accentColor.opacity(0.16) : Color(nsColor: .quaternarySystemFill))
        )
        // the real card, for the Getting Started tip that points at it (ON2)
        .background(TipAnchorMarker())
        .overlay {
            // a drop is about to be taken: the card says so with the system's accent, nothing else changes
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: targeted ? 2 : 0)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .onDrop(of: [UTType.fileURL], delegate: DropStackDrop(targeted: $targeted))
        .contextMenu {
            Button(String(localized: "Hide Drop Stack")) { DropStackVisibility.shared.toggle() }
        }
        // a row of the sidebar list that is no row: no selection, no separator, no row fill, edge to edge
        .selectionDisabled()
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Drop Stack"))
        .accessibilityIdentifier("dropstack.card")
    }

    // MARK: empty

    private var emptyZone: some View {
        VStack(spacing: 6) {
            Image(systemName: "square.stack.3d.down.right")
                .font(.title2)
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary)
                .accessibilityHidden(true)
            // a sidebar row truncates to one line unless told otherwise
            Text("Drag files here to collect them, then move them together")
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .lineLimit(5)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                // clear of the dashed edge
                .padding(.horizontal, 8)
                .accessibilityIdentifier("dropstack.empty")
        }
        .frame(maxWidth: .infinity, minHeight: 78)
        .padding(.vertical, 6)
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.55))
                .allowsHitTesting(false)
        }
    }

    // MARK: with items

    @ViewBuilder
    private func filled(_ store: DropStackStore) -> some View {
        let summary = store.summary
        // the fan (the handle the whole stack is dragged out by) beside the title and the numbers: the card is the first thing in a narrow
        // sidebar, so it stays short and Favorites stay in view
        HStack(alignment: .center, spacing: 8) {
            // the count sits on the pile like a Dock badge (so the title keeps the narrow width); it lets presses through to the drag handle
            ZStack(alignment: .topTrailing) {
                StackFan(store: store, context: context)
                Text("\(store.count)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor))
                    .offset(x: 4, y: -3)
                    .allowsHitTesting(false)
                    .accessibilityLabel(String(localized: "\(Formatting.itemCount(store.count))"))
                    .accessibilityIdentifier("dropstack.count")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Drop Stack")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(summary.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(summary.note ?? "")
                    .accessibilityIdentifier("dropstack.summary")
            }
            Spacer(minLength: 0)
        }

        HStack(spacing: 4) {
            Button {
                store.setExpanded(!store.expanded)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(store.expanded ? 90 : 0))
                        .accessibilityHidden(true)
                    Text(store.expanded ? String(localized: "Hide items") : String(localized: "Show items"))
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(store.expanded ? String(localized: "Hide the items of the Drop Stack") : String(localized: "Show the items of the Drop Stack"))
            .accessibilityIdentifier("dropstack.toggle-items")
            Spacer(minLength: 0)
            Button(String(localized: "Clear")) { store.clear() }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .font(.caption)
                .lineLimit(1)
                .fixedSize()
                .disabled(store.busy)
                .accessibilityLabel(String(localized: "Clear Drop Stack"))
                .accessibilityIdentifier("dropstack.clear")
        }

        if store.expanded { itemList(store) }

        actions(store)
    }

    private static let rowHeight: CGFloat = 30
    /// Five rows; more scroll inside the card.
    private static let listMaxHeight: CGFloat = 150

    private func itemList(_ store: DropStackStore) -> some View {
        let height = min(CGFloat(store.count) * Self.rowHeight, Self.listMaxHeight)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(store.paths, id: \.self) { path in
                    DropStackRow(path: path, store: store)
                        .frame(height: Self.rowHeight)
                }
            }
        }
        .scrollIndicators(.automatic)
        .frame(height: height)
        .accessibilityIdentifier("dropstack.list")
    }

    private func actions(_ store: DropStackStore) -> some View {
        let canGo = !store.available.isEmpty && !store.busy
        return VStack(alignment: .leading, spacing: 6) {
            // side by side where the sidebar is wide enough (the artboard), one above the other in a narrow one
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    moveButton(canGo)
                    copyButton(canGo)
                }
                VStack(spacing: 6) {
                    moveButton(canGo)
                    copyButton(canGo)
                }
            }
            // NB11: send what the stack holds to a computer with Super Drop (a copy: the stack keeps its items). Only once Super Drop was used,
            // so the card stays as short as it was for everybody else.
            if SuperDropService.shared.isInUse {
                SuperDropStackSendMenu(roots: { store.roots.map { URL(fileURLWithPath: $0) } }, enabled: canGo)
            }
            Toggle(isOn: Binding(get: { store.keepAfterMove }, set: { store.setKeepAfterMove($0) })) {
                Text("Keep the stack after moving")
                    .font(.caption)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .accessibilityIdentifier("dropstack.keep")
        }
    }

    private func moveButton(_ enabled: Bool) -> some View {
        Button { DropStackActions.chooseAndTransfer(.move, in: context) } label: { Text("Move all to…").frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(!enabled)
            .help(String(localized: "Choose a folder and move every item of the stack into it"))
            .accessibilityIdentifier("dropstack.move-all")
    }

    private func copyButton(_ enabled: Bool) -> some View {
        Button { DropStackActions.chooseAndTransfer(.copy, in: context) } label: { Text("Copy all to…").frame(maxWidth: .infinity) }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!enabled)
            .help(String(localized: "Choose a folder and copy every item of the stack into it"))
            .accessibilityIdentifier("dropstack.copy-all")
    }

    private func noticeLine(_ notice: DropStackStore.Notice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if DropStackStore.shared.busy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: notice.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(notice.isProblem ? Color.orange : Color.green)
                    .accessibilityHidden(true)
            }
            Text(notice.text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("dropstack.notice")
    }
}

// MARK: - one item

/// One item of the list: its icon, its name, the folder it comes from, and ✕. An item that is gone is dimmed and says "Missing" for a moment
/// before it leaves; one on a disk that is not connected stays, dimmed.
private struct DropStackRow: View {
    let path: String
    let store: DropStackStore

    var body: some View {
        let probe = store.probes[path]
        let status = probe?.status ?? .present
        let name = probe?.entry?.name ?? (path as NSString).lastPathComponent
        let source = DropStack.sourceFolderName(of: path)
        let note = store.reasons[path] ?? Self.caption(for: status, vanishing: store.isVanishing(path))
        HStack(spacing: 6) {
            Image(nsImage: Self.icon(probe?.entry, path: path))
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
                .opacity(status == .present ? 1 : 0.45)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).font(.callout).lineLimit(1).truncationMode(.middle)
                Text(note.map { "\(source) · \($0)" } ?? source)
                    .font(.caption2)
                    .foregroundStyle(store.reasons[path] != nil ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .opacity(status == .present ? 1 : 0.55)
            .help(store.reasons[path] ?? path)
            Spacer(minLength: 2)
            Button {
                store.remove(path)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(store.busy)
            .accessibilityLabel(String(localized: "Remove \(name) from Drop Stack"))
            .accessibilityIdentifier("dropstack.remove:\(path)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(note.map { "\(name), from \(source), \($0)" } ?? "\(name), from \(source)")
        .accessibilityIdentifier("dropstack.row:\(path)")
    }

    private static func caption(for status: DropStackCheck.Status, vanishing: Bool) -> String? {
        switch status {
        case .present: return nil
        case .missing: return vanishing ? String(localized: "Missing — removing") : String(localized: "Missing")
        case .offline: return String(localized: "Disk not connected")
        }
    }

    @MainActor
    static func icon(_ entry: FileEntry?, path: String) -> NSImage {
        if let entry {
            FolderIconsGeneration.shared.touch(entry.url.path)  // X16: drawn again when a folder's Quick Look icon arrives
            return BakedIcons.shared.icon(for: entry, points: 16, scale: 2)
        }
        return NSWorkspace.shared.icon(for: UTType.item)
    }
}

// MARK: - the fan

/// The stack as a pile of its own icons (up to three, the last collected on top; a picture's thumbnail where Quick Look has one), and the
/// handle the whole stack is dragged out by.
private struct StackFan: View {
    let store: DropStackStore
    let context: WindowContext
    @State private var thumbnails: [String: NSImage] = [:]

    private static let side: CGFloat = 30

    var body: some View {
        // bottom to top: the three most recently collected
        let shown = Array(store.available.suffix(3))
        let tilts: [Double] = shown.count == 1 ? [0] : shown.count == 2 ? [-7, 5] : [-10, 0, 10]
        ZStack {
            ForEach(Array(shown.enumerated()), id: \.element) { index, path in
                Image(nsImage: thumbnails[path] ?? DropStackRow.icon(store.probes[path]?.entry, path: path))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: Self.side, height: Self.side)
                    .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
                    .rotationEffect(.degrees(tilts[index]))
                    .offset(x: CGFloat(index - (shown.count - 1)) * 2 + CGFloat(shown.count - 1), y: CGFloat(shown.count - 1 - index) * -1)
            }
        }
        .frame(width: 40, height: 40)
        .contentShape(Rectangle())
        .overlay { DropStackDragHandle(context: context).accessibilityHidden(true) }
        .task(id: shown) {
            for path in shown where thumbnails[path] == nil {
                guard let entry = store.probes[path]?.entry else { continue }
                if let thumbnail = await ThumbnailService.shared.thumbnail(for: entry, size: Self.side, scale: 2, style: .icon) {
                    thumbnails[path] = thumbnail.image
                }
            }
        }
        .help(String(localized: "Drag the stack onto a folder to move all its items · hold ⌥ to copy"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Drop Stack, \(Formatting.itemCount(store.count)). Drag to take all items out together."))
        .accessibilityIdentifier("dropstack.fan")
    }
}

// MARK: - dropping on the card

/// What the card does with a drag: it COLLECTS. Whatever the drag is (a Hap drag or Finder's), the items are added as references and no file is
/// touched — the answer is a "+" cursor (`copy`), never a move, so the source never believes its files left.
@MainActor
struct DropStackDrop: DropDelegate {
    @Binding var targeted: Bool

    func validateDrop(info: DropInfo) -> Bool { !currentURLs().isEmpty || info.hasItemsConforming(to: [UTType.fileURL]) }

    func dropEntered(info: DropInfo) { targeted = true }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

    func dropExited(info: DropInfo) { targeted = false }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        // the drag's own pasteboard answers at once (what the other drop sites of the sidebar read); the providers are the fallback for a
        // pasteboard that carries file promises rather than URLs
        let urls = currentURLs()
        if !urls.isEmpty {
            FileDrop.shared.record("collect", urls: urls)
            DropStackStore.shared.add(urls)
            return true
        }
        let providers = info.itemProviders(for: [UTType.fileURL])
        guard !providers.isEmpty else { return false }
        Task {
            let loaded = await FileURLs.load(from: providers)
            if !loaded.isEmpty {
                FileDrop.shared.record("collect", urls: loaded)
                DropStackStore.shared.add(loaded)
            }
        }
        return true
    }

    private func currentURLs() -> [URL] { FileDrop.shared.urls(in: FileDrop.shared.dragPasteboard) }
}
