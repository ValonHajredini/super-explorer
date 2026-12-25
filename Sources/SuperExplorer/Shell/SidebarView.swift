import AppKit
import SuperExplorerCore
import SwiftUI
import UniformTypeIdentifiers

/// The sidebar: one native `List(.sidebar)` whose sections come from the `sidebarSections` contributions — the system's
/// source list: collapsible headers ("Hide" / "Show" on hover), icons that follow System Settings' sidebar icon size,
/// native reordering and insertion lines. Rows that carry a `url` navigate the active pane and are highlighted while the
/// pane is exactly there.
struct SidebarView: View {
    let context: WindowContext
    private let state = SidebarState.shared

    var body: some View {
        let _ = (state.rebuilds += 1)
        let model = context.model
        let sections = context.registry.sidebarSections.items
        let listSections = sections.filter { $0.placement == .list && $0.isOff?() != true }
        let bottomSections = sections.filter { $0.placement == .bottom }
        // the row of the pane a click here moves: for a terminal that is the file pane beside it (TM2)
        let filesID = model.activeTab.filePane(near: model.activePane.id)
        let current = (filesID.flatMap { model.pane($0) } ?? model.activePane).path

        // every row's data is read here, in the body, so what they read from an @Observable keeps the sidebar current
        let resolved: [(SidebarSectionContribution, [SidebarItem])] = listSections.map { section in
            if case .items(let make) = section.content { return (section, make(context)) }
            return (section, [])
        }.filter { section, items in !(section.hidesWhenEmpty && section.emptyHint == nil && items.isEmpty) }
        let allItems = resolved.flatMap(\.1)
        let selected = (allItems.first(where: \.isCurrent) ?? allItems.first { $0.url?.fileNormalized == current })?.id

        List(
            selection: Binding<String?>(
                get: { selected },
                set: { newValue in
                    guard let id = newValue, let item = allItems.first(where: { $0.id == id }) else { return }
                    if let activate = item.activate {
                        activate(context)
                    } else if let url = item.url {
                        model.navigate(model.activePane.id, to: url)
                    }
                    returnKeysToThePane()
                })
        ) {
            ForEach(resolved, id: \.0.id) { section, items in
                sectionView(section, items: items, selected: selected)
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("sidebar")
        .background(SidebarKeysStayInTheList())
        // a bar, not a plain inset: the system gives a bar its own scroll edge, so the rows that scroll under the pinned card (a
        // sidebar longer than the window: a long Tags section, a Drop Stack with its list open) fade under the scroll-edge effect
        // instead of showing through it, text over text. The hard edge: with the folder's row and its legend (FS1) the card is tall
        // enough that the soft fade left the rows under it readable behind its text
        .pinnedBottomBar {
            VStack(spacing: 0) {
                ForEach(bottomSections) { section in
                    if case .view(let make) = section.content { make(context) }
                }
            }
        }
    }

    /// The fallback for `SidebarKeysStayInTheList` (should SwiftUI ever build the list from something else than an outline
    /// view): a mouse click that did give the sidebar the focus hands it back to the file list once the click is over.
    private func returnKeysToThePane() {
        guard let type = NSApp.currentEvent?.type, type == .leftMouseDown || type == .leftMouseUp else { return }
        let context = context
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated {
                guard let window = context.window, window.attachedSheet == nil, window.firstResponder is NSOutlineView else { return }
                (window.contentViewController as? MainSplitViewController)?.focusActivePane()
            }
        }
    }

    private enum Entry: Identifiable {
        case item(SidebarItem)
        case hint(String, String)
        var id: String {
            switch self {
            case .item(let item): return item.id
            case .hint(let sectionID, _): return "\(sectionID).empty"
            }
        }
    }

    // MARK: sections

    @ViewBuilder
    private func sectionView(_ section: SidebarSectionContribution, items: [SidebarItem], selected: String?) -> some View {
        if let title = section.title {
            Section(isExpanded: state.binding(for: section.id)) {
                sectionBody(section, items: items, selected: selected)
            } header: {
                Text(title).accessibilityIdentifier("sidebar.header:\(section.id)")
            }
        } else {
            Section { sectionBody(section, items: items, selected: selected) }
        }
    }

    @ViewBuilder
    private func sectionBody(_ section: SidebarSectionContribution, items: [SidebarItem], selected: String?) -> some View {
        switch section.content {
        case .items:
            // An empty section keeps ONE row — its hint — so there is still a place between rows to drop folders into
            // (a `ForEach` with nothing in it has no insertion point).
            let entries: [Entry] = items.isEmpty ? (section.emptyHint.map { [.hint(section.id, $0)] } ?? []) : items.map { .item($0) }
            ForEach(entries) { entry in
                switch entry {
                case .item(let item): row(item, current: item.id == selected).tag(item.id)
                case .hint(let sectionID, let text):
                    Text(text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .moveDisabled(true)
                        .selectionDisabled()
                        .accessibilityIdentifier("sidebar.empty:\(sectionID)")
                }
            }
            .onMove(perform: section.reorder.map { reorder in { offsets, destination in reorder(offsets, destination) } })
            .insertingFiles(section.dropURLs.map { drop in { index, urls in drop(urls, index, context) } })
        case .view(let make):
            make(context)
        }
    }

    // MARK: rows

    @ViewBuilder
    private func row(_ item: SidebarItem, current: Bool) -> some View {
        // a `Label` is a standard source-list row: the system sizes and tints its icon (System Settings ▸ Appearance ▸ Sidebar icon size)
        Label {
            HStack(spacing: 4) {
                // the name is the row's test handle and what VoiceOver reads; a trailing button stays an element of its own
                Text(item.title).lineLimit(1)
                    .accessibilityHint(item.isDimmed ? (item.help ?? "") : "")
                    .accessibilityIdentifier(item.accessibilityID)
                    .accessibilityAddTraits(current ? .isSelected : [])
                if let trailing = item.trailingText {
                    Spacer(minLength: 4)
                    Text(trailing).font(.caption).foregroundStyle(.secondary)
                }
                if let accessory = item.accessory {
                    Spacer(minLength: 4)
                    SidebarAccessoryButton(accessory: accessory) { accessory.action(context) }
                        .frame(width: 18, height: 18)
                }
            }
            // the whole width of the row answers a right-click and takes a drop, not only the letters
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        } icon: {
            if let symbol = item.symbol {
                Image(systemName: symbol)
            } else if let icon = item.icon {
                Image(nsImage: icon)
            }
        }
        // a coloured symbol (a tag's dot): the system's own per-row tint, which it also keeps while the row is selected
        .listItemTint(item.tint.map { ListItemTint.fixed(Color(nsColor: $0)) })
        .opacity(item.isDimmed ? 0.45 : 1)  // a folder that is gone
        .help(item.help ?? "")
        .contextMenu {
            ForEach(item.menu) { entry in
                Button(entry.title) { entry.run(context) }
            }
        }
        .dropOnRow(item, context: context)
    }
}

// MARK: drops

extension DynamicViewContent {
    /// Files dropped between the rows (the native insertion line), when the section takes them.
    @ViewBuilder
    fileprivate func insertingFiles(_ handler: ((Int, [URL]) -> Void)?) -> some View {
        if let handler {
            self.onInsert(of: [UTType.fileURL]) { index, providers in
                Task { @MainActor in handler(index, await FileURLs.load(from: providers)) }
            }
        } else {
            self
        }
    }
}

extension View {
    /// A drop ON a row: D1's seam (`SidebarDropSeam`). Rows only take drops while a handler is installed.
    @ViewBuilder
    fileprivate func dropOnRow(_ item: SidebarItem, context: WindowContext) -> some View {
        if let url = item.url, let delegate = SidebarDropSeam.shared.delegate {
            self.onDrop(of: [UTType.fileURL], delegate: delegate(url, context))
                .overlay { SidebarSpringBlink(folder: url) }
        } else if let url = item.url, let handler = SidebarDropSeam.shared.handler {
            // `-> Bool` spelled out: the SDK also has an overload whose action returns nothing, which would drop the handler's answer
            self.dropDestination(for: URL.self) { (urls: [URL], _: CGPoint) -> Bool in
                handler(SidebarDropSeam.SidebarDrop(urls: urls.map(\.fileNormalized), folder: url, window: context))
            }
        } else if item.url == nil, let fileDrop = item.fileDrop {
            // NB11: a row that names no folder (a computer of Super Drop) takes files through its own delegate
            self.onDrop(of: [UTType.fileURL], delegate: fileDrop(context))
                .overlay {
                    if item.isDropTarget?() == true {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        } else {
            self
        }
    }
}

enum FileURLs {
    /// The file URLs the item providers of a drop carry, in order.
    @MainActor
    static func load(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            if let url = await load(provider) { urls.append(url) }
        }
        return urls
    }

    private static func load(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url.flatMap { $0.isFileURL ? $0.fileNormalized : nil })
            }
        }
    }
}

/// A row's trailing button (Eject): a stock borderless `NSButton` with an SF Symbol, like the one in Finder's sidebar.
/// An AppKit button (not a SwiftUI one) so it is a real accessibility element with a label, a frame and an identifier.
private struct SidebarAccessoryButton: NSViewRepresentable {
    let accessory: SidebarAccessory
    let action: () -> Void

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton()
        button.cell = AccessoryButtonCell()
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = .secondaryLabelColor
        button.target = context.coordinator
        button.action = #selector(Coordinator.fire)
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.image = NSImage(systemSymbolName: accessory.symbol, accessibilityDescription: accessory.label)
        button.toolTip = accessory.label
        button.setAccessibilityLabel(accessory.label)
        button.setAccessibilityIdentifier(accessory.identifier)
    }

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    /// AppKit exposes a button to accessibility through its CELL; the identifier lives on the button, so hand it over.
    final class AccessoryButtonCell: NSButtonCell {
        override func accessibilityIdentifier() -> String { controlView?.accessibilityIdentifier() ?? "" }
    }

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func fire() { action() }
    }
}

/// Finder's sidebar never takes the keyboard: a click on a row goes there and the keys stay with the file list — the row
/// is highlighted grey, never as the focused list, and ↓ right after the click walks the files. SwiftUI's sidebar list is
/// an `NSOutlineView`, which takes the focus on every click (and, giving it back afterwards, leaves the row it deselected
/// drawn bold), so the outline view is told to refuse it. VoiceOver and the row's own press are not affected.
private struct SidebarKeysStayInTheList: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.apply() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        /// The list is a sibling somewhere under the sidebar's hosting view; it may not exist yet when this view does.
        func apply() {
            guard window != nil else { return }
            var root: NSView = self
            while let parent = root.superview, !(root is NSHostingView<SidebarView>) { root = parent }
            if let outline = Self.outline(in: root) {
                outline.refusesFirstResponder = true
            } else {
                Task { @MainActor [weak self] in
                    guard let self, self.window != nil, let outline = Self.outline(in: root) else { return }
                    outline.refusesFirstResponder = true
                }
            }
        }

        private static func outline(in view: NSView) -> NSOutlineView? {
            if let outline = view as? NSOutlineView { return outline }
            for child in view.subviews { if let found = outline(in: child) { return found } }
            return nil
        }
    }
}

private extension View {
    /// `bar` pinned under the list: on macOS 26 a system bar with its own (hard) scroll edge; on macOS 15, which has none, a plain inset
    /// on the material the sidebar draws.
    @ViewBuilder func pinnedBottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(macOS 26, *) {
            scrollEdgeEffectStyle(.hard, for: .bottom).safeAreaBar(edge: .bottom, spacing: 0) { bar() }
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) { bar() }
        }
    }
}
