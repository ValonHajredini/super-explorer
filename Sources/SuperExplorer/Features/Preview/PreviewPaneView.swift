import AppKit
import SuperExplorerCore
import SwiftUI

/// The preview pane: the content (a renderer's view, or the info card's large icon) over the title block, the information rows
/// and the actions — the order of Finder's own preview pane. All of it is transparent, so the inspector's Liquid Glass shows through.
struct PreviewPaneView: View {
    let state: PreviewPaneState
    let context: WindowContext

    var body: some View {
        VStack(spacing: 0) {
            content
            PreviewInfoSection(state: state, context: context)
        }
    }

    @ViewBuilder private var content: some View {
        if let controller = state.content {
            // `contentKey` changes with the controller: SwiftUI makes a new host for it
            PreviewContentHost(controller: controller)
                .clipped()
                .id(state.contentKey)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
        } else {
            PreviewHeroView(state: state)
                .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
        }
    }
}

/// Hosts a renderer's view controller. The renderer gets exactly the room it is offered, whatever its views would like (a long
/// line of text, a wide table): it fills the area above the title and can never widen the pane or push the information off it.
struct PreviewContentHost: NSViewControllerRepresentable {
    let controller: NSViewController
    func makeNSViewController(context: Context) -> NSViewController { controller }
    func updateNSViewController(_ nsViewController: NSViewController, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: NSViewController, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

// MARK: the info card's picture

/// The large icon (or a thumbnail, once `PreviewArtwork.thumbnail` has one) of what no renderer claims; stacked icons for a selection of several.
struct PreviewHeroView: View {
    let state: PreviewPaneState

    var body: some View {
        Group {
            switch state.target {
            case .folder(let entry), .single(let entry):
                HeroIcon(entry: entry)
            case .multiple(let entries):
                StackedIcons(entries: entries)
            case .none:
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct HeroIcon: View {
    static let size: CGFloat = 128
    let entry: FileEntry
    @State private var thumbnail: NSImage?

    var body: some View {
        Image(nsImage: thumbnail ?? PreviewArtwork.icon(for: entry, size: Self.size))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: Self.size, maxHeight: Self.size)
            .accessibilityLabel(entry.name)
            .accessibilityIdentifier("preview.icon")
            .task(id: entry) {
                thumbnail = nil
                if let provider = PreviewArtwork.thumbnail { thumbnail = await provider(entry, Self.size * 2) }
            }
    }
}

/// Up to three icons of the selection, fanned like a stack of papers.
private struct StackedIcons: View {
    let entries: [FileEntry]
    private var shown: [FileEntry] { Array(entries.prefix(3)) }

    var body: some View {
        ZStack {
            ForEach(Array(shown.enumerated().reversed()), id: \.element.id) { index, entry in
                Image(nsImage: PreviewArtwork.icon(for: entry, size: 104))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 104, height: 104)
                    .rotationEffect(.degrees(Double(index) * 6 - (shown.count > 1 ? 6 : 0)))
                    .offset(x: CGFloat(index) * 10 - 10, y: CGFloat(index) * -4)
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PreviewText.itemsLabel(entries.count))
        .accessibilityIdentifier("preview.icon")
    }
}

// MARK: title, information, actions

struct PreviewInfoSection: View {
    let state: PreviewPaneState
    let context: WindowContext

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // the name and, at its right, the header actions (Open Full Size). They sit in the title's own row — never over the content
            // above, where they would cover a renderer's page, picture or scroll bar.
            HStack(alignment: .top, spacing: 8) {
                if let heading = state.heading {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(heading.title)
                            .font(.headline)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("preview.title")
                        Text(heading.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .accessibilityIdentifier("preview.subtitle")
                    }
                    .accessibilityElement(children: .contain)
                }
                Spacer(minLength: 0)
                PreviewHeaderActions(context: context)
            }
            let rows = state.rows(in: context.registry)
            if !rows.isEmpty {
                Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 5) {
                    ForEach(rows) { row in
                        GridRow {
                            Text(row.label)
                                .foregroundStyle(.secondary)
                                .gridColumnAlignment(.leading)
                            rowValue(row)
                        }
                        .font(.callout)
                    }
                }
            }
            if let entry = state.target.entry {
                // blocks other features add under the rows (LB1's "Apps for this folder")
                ForEach(context.registry.previewSections.items.filter { $0.when?(entry) ?? true }) { section in
                    // a group of its own (so the identifier does not overwrite the section's own ones)
                    section.view(context, entry)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("preview.section:\(section.id)")
                }
            }
            PreviewActionsBar(context: context)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 16)
    }

    @ViewBuilder private func rowValue(_ row: PreviewRow) -> some View {
        switch row.value {
        case .text(let text):
            Text(text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("preview.row:\(row.label)")
        case .tags(let tags):
            Text(Self.tagsText(tags))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(tags.map(\.name).joined(separator: ", "))
                .accessibilityIdentifier("preview.row:\(row.label)")
        case .folder(let url):
            // A link-looking `Text` with a tap, not a `Button`: the in-process driver can find and click a text, and the
            // system's accessibility node for a SwiftUI button gives it no frame to click.
            Text(url.path)
                .foregroundStyle(Color(nsColor: .linkColor))
                .lineLimit(3)
                .truncationMode(.middle)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
                .onTapGesture { showInPane(url) }
                // the system's link pointer (a pushed cursor would stay when the row goes away under the pointer — its own click does that)
                .pointerStyle(.link)
                .help("Show in the active pane")
                .accessibilityAddTraits(.isLink)
                .accessibilityAction { showInPane(url) }
                .accessibilityIdentifier("preview.row:\(row.label)")
        }
    }

    /// "● Red, ● Work": a dot in the tag's colour (grey for a tag without one) before each name.
    static func tagsText(_ tags: [PreviewTagDot]) -> AttributedString {
        var text = AttributedString()
        for (index, tag) in tags.enumerated() {
            if index > 0 { text += AttributedString(", ") }
            var dot = AttributedString("●")
            dot.foregroundColor = Color(nsColor: tag.color ?? .tertiaryLabelColor)
            text += dot
            text += AttributedString(" \(tag.name)")
        }
        return text
    }

    private func showInPane(_ url: URL) {
        guard let entry = state.target.entry else { return }
        context.model.navigate(context.model.activePane.id, to: url, select: [entry.url])
    }
}

/// Open · Open With · More… — the actions of the selection (`previewActions`): stock `NSButton`s, like the buttons of Finder's own
/// preview pane. A button with a `menu` (Open With) and More… drop their menus under themselves.
struct PreviewActionsBar: View {
    let context: WindowContext

    var body: some View {
        let ctx = context.commandContext()
        let applicable = context.registry.applicablePreviewActions(ctx)
        let buttons = applicable.filter { $0.placement == .button }
        let more = applicable.filter { $0.placement == .more }
        if !buttons.isEmpty || !more.isEmpty {
            PreviewActionButtons(
                buttons: buttons.map { item(for: $0, ctx) },
                more: more.map { item(for: $0, ctx) }, selection: { ctx.selection.map(\.url.path) })
                .frame(maxWidth: .infinity)
                .frame(height: 28)
        }
    }

    private func item(for action: PreviewActionContribution, _ ctx: CommandContext) -> Item {
        let run: @MainActor () -> Void = { action.run(ctx) }
        var menu: (@MainActor () -> [PreviewMenuEntry])?
        if let make = action.menu { menu = { make(ctx) } }
        return Item(id: action.id, title: action.title, run: run, menu: menu)
    }

    struct Item {
        let id: String
        let title: String
        let run: @MainActor () -> Void
        let menu: (@MainActor () -> [PreviewMenuEntry])?
    }
}

/// The buttons as AppKit controls: VoiceOver and the test driver see real `AXButton`s with frames.
struct PreviewActionButtons: NSViewRepresentable {
    let buttons: [PreviewActionsBar.Item]
    let more: [PreviewActionsBar.Item]
    /// The paths the actions act on (for the e2e popup seam) — asked only when a menu is kept for the driver: mapping a selection of
    /// 100,000 entries on every redraw would cost the main thread (L1's ⌘A budget).
    var selection: @MainActor () -> [String] = { [] }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 8
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return stack
    }

    func updateNSView(_ stack: NSStackView, context: Context) {
        let coordinator = context.coordinator
        coordinator.actions = Dictionary(uniqueKeysWithValues: (buttons + more).map { ($0.id, $0) })
        coordinator.moreItems = more
        coordinator.selection = selection
        let signature = buttons.map(\.id) + ["|"] + more.map(\.id)
        guard coordinator.signature != signature else { return }
        coordinator.signature = signature
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // a button that was made once is used again (X28: AppKit keeps some 2.5 KB for every control that leaves a window for good)
        for item in buttons {
            stack.addArrangedSubview(
                coordinator.made[item.id, orMake: {
                    let button = NSButton(title: item.title, target: coordinator, action: #selector(Coordinator.press(_:)))
                    button.identifier = NSUserInterfaceItemIdentifier(item.id)
                    button.bezelStyle = .rounded
                    button.controlSize = .regular
                    button.lineBreakMode = .byTruncatingTail
                    return button
                }])
        }
        if !more.isEmpty {
            // a push button like the others that drops its menu under itself (Finder's own "More…")
            stack.addArrangedSubview(
                coordinator.made["preview.more", orMake: {
                    let button = NSButton(title: String(localized: "More…"), target: coordinator, action: #selector(Coordinator.showMore(_:)))
                    button.identifier = NSUserInterfaceItemIdentifier("preview.more")
                    button.bezelStyle = .rounded
                    button.controlSize = .regular
                    return button
                }])
        }
    }

    @MainActor final class Coordinator: NSObject {
        var made = KeptButtons()
        var actions: [String: PreviewActionsBar.Item] = [:]
        var signature: [String] = []
        var moreItems: [PreviewActionsBar.Item] = []
        private var entries: [PreviewMenuEntry] = []

        var selection: @MainActor () -> [String] = { [] }

        @objc func press(_ sender: NSButton) {
            guard let id = sender.identifier?.rawValue, let item = actions[id] else { return }
            if let menu = item.menu { popUp(menu(), under: sender, title: item.title) } else { item.run() }
        }

        @objc func showMore(_ sender: NSButton) {
            popUp(
                moreItems.map { item in PreviewMenuEntry(title: item.title, run: item.run) }, under: sender,
                title: String(localized: "More…"))
        }

        private func popUp(_ entries: [PreviewMenuEntry], under sender: NSButton, title: String) {
            self.entries = entries
            let menu = NSMenu(title: title)
            menu.autoenablesItems = false
            for (index, entry) in entries.enumerated() {
                if entry.isSeparator {
                    menu.addItem(.separator())
                    continue
                }
                let item = NSMenuItem(title: entry.title, action: entry.enabled ? #selector(pick(_:)) : nil, keyEquivalent: "")
                item.target = self
                item.tag = index
                item.image = entry.icon
                item.isEnabled = entry.enabled
                menu.addItem(item)
            }
            // a popup is modal: an e2e app keeps it for the driver's `menu` verb (["Context Menu", "Copy Path"]) instead of showing it
            if AppServices.shared.environment.isE2E {
                ContextMenuBuilder.keepForTests(menu, selection: selection())
                return
            }
            // under the button: its bottom edge, whichever way the button's coordinates run
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.height + 4 : -4), in: sender)
        }

        @objc private func pick(_ sender: NSMenuItem) {
            guard entries.indices.contains(sender.tag) else { return }
            entries[sender.tag].run()
        }
    }
}

/// The buttons a row has made so far, by what they do: one that is needed again goes back in instead of a new one.
@MainActor struct KeptButtons {
    private var buttons: [String: NSButton] = [:]

    subscript(id: String, orMake make: () -> NSButton) -> NSButton {
        mutating get {
            if let button = buttons[id] { return button }
            let button = make()
            buttons[id] = button
            return button
        }
    }
}

extension PreviewActionContribution: Identifiable {}
extension PreviewSectionContribution: Identifiable {}

/// Small icon buttons at the right of the pane's title (`previewActions` with the `.header` placement: "Open Full Size").
/// A button is 28 pt to press and its symbol about 16 pt, so the row is pulled up and out by the difference: the symbol lines up
/// with the first line of the title and with the pane's right margin.
struct PreviewHeaderActions: View {
    let context: WindowContext

    var body: some View {
        let ctx = context.commandContext()
        let actions = context.registry.previewActions.items.filter { $0.placement == .header && ($0.when?(ctx) ?? true) }
        if !actions.isEmpty {
            PreviewHeaderButtons(items: actions.map { action in (action.id, action.title, action.symbol ?? "ellipsis", { action.run(ctx) } as @MainActor () -> Void) })
                .frame(width: CGFloat(actions.count) * 28, height: 28)
                .padding(.top, -5)
                .padding(.trailing, -6)
        }
    }
}

/// Borderless icon buttons (AppKit, so VoiceOver and the test driver see real buttons with a label and a frame).
struct PreviewHeaderButtons: NSViewRepresentable {
    let items: [(id: String, title: String, symbol: String, run: @MainActor () -> Void)]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 0
        return stack
    }

    func updateNSView(_ stack: NSStackView, context: Context) {
        let coordinator = context.coordinator
        coordinator.runs = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.run) })
        let signature = items.map(\.id)
        guard coordinator.signature != signature else { return }
        coordinator.signature = signature
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for item in items {
            stack.addArrangedSubview(
                coordinator.made[item.id, orMake: {
                    let button = NSButton(
                        image: NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.title) ?? NSImage(),
                        target: coordinator, action: #selector(Coordinator.press(_:)))
                    button.identifier = NSUserInterfaceItemIdentifier(item.id)
                    button.isBordered = false
                    button.bezelStyle = .toolbar
                    button.imagePosition = .imageOnly
                    button.contentTintColor = .secondaryLabelColor
                    button.toolTip = item.title
                    button.setAccessibilityLabel(item.title)
                    button.widthAnchor.constraint(equalToConstant: 28).isActive = true
                    button.heightAnchor.constraint(equalToConstant: 28).isActive = true
                    return button
                }])
        }
    }

    @MainActor final class Coordinator: NSObject {
        var made = KeptButtons()
        var runs: [String: @MainActor () -> Void] = [:]
        var signature: [String] = []
        @objc func press(_ sender: NSButton) { sender.identifier.flatMap { runs[$0.rawValue] }?() }
    }
}
