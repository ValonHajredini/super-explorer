import AppKit
import SuperExplorerCore
import SwiftUI

/// The window of "Bring your Finder favorites": a real titled window with a transparent title bar, like Welcome's — not resizable, never a tab, not
/// in the session, not modal — over the browser window in front.
@MainActor
final class FinderImportWindowController: NSWindowController, NSWindowDelegate, CloseableAuxiliaryWindow {
    static let shared = FinderImportWindowController()

    private init() {
        let window = FinderImportWindow(
            contentRect: NSRect(origin: .zero, size: FinderImportView.size(rows: 1)), styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = String(localized: "Import Favorites from Finder")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        // also over a window that came back in full screen
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.setAccessibilityIdentifier("finder-import-window")
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    var isOpen: Bool { window?.isVisible == true }

    /// Show it, as tall as its list needs; already open, it comes forward.
    func show(rows: Int) {
        guard let window else { return }
        if !isOpen {
            let hosting = NSHostingView(rootView: FinderImportView())
            hosting.sizingOptions = []
            window.contentView = hosting
            window.setContentSize(FinderImportView.size(rows: rows))
            center(window)
        }
        window.makeKeyAndOrderFront(nil)
    }

    private func center(_ window: NSWindow) {
        guard let anchor = AppServices.shared.windows.focused?.window, anchor.isVisible else {
            window.center()
            return
        }
        var origin = NSPoint(x: anchor.frame.midX - window.frame.width / 2, y: anchor.frame.midY - window.frame.height / 2)
        if let visible = (anchor.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX), visible.maxX - window.frame.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - window.frame.height)
        }
        window.setFrameOrigin(origin)
    }

    func windowWillClose(_ notification: Notification) { FinderImport.shared.windowClosed() }
}

/// Esc and ⌘W close (Return is the default button's).
private final class FinderImportWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { performClose(nil) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection(KeyChord.relevantModifiers) == .command,
            event.charactersIgnoringModifiers?.lowercased() == "w"
        {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The picture, the question, the folders with a checkbox each, and the two answers.
struct FinderImportView: View {
    private let model = FinderImport.shared

    static let width: CGFloat = 520
    private static let bandHeight: CGFloat = 200
    private static let rowHeight: CGFloat = 40
    private static let margin: CGFloat = 32
    private static let headingHeight: CGFloat = 90
    /// Rows on screen at once; with more, a half row says that the list scrolls.
    private static let visibleRows = 5

    private static func listHeight(rows: Int) -> CGFloat {
        CGFloat(rows > visibleRows ? Double(visibleRows) + 0.5 : Double(max(rows, 1))) * rowHeight
    }

    static func size(rows: Int) -> NSSize { NSSize(width: width, height: bandHeight + headingHeight + listHeight(rows: rows) + 116) }

    var body: some View {
        VStack(spacing: 0) {
            WelcomeBand(name: .favorites, width: Self.width, height: Self.bandHeight)
            VStack(spacing: 6) {
                Text("Bring your Finder favorites?")
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("finder-import.title")
                Text("These folders are in Finder’s sidebar but not in Super Explorer’s yet. The ones you choose are added to its Favorites.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("finder-import.subtitle")
            }
            .padding(.horizontal, Self.margin)
            .frame(height: Self.headingHeight, alignment: .top)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.rows) { row in
                        FinderImportRow(row: row)
                            .frame(height: Self.rowHeight)
                    }
                }
                .padding(.horizontal, 14)
            }
            .frame(height: Self.listHeight(rows: model.rows.count))
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            .padding(.horizontal, Self.margin)
            Spacer(minLength: 0)
            Text("You can do this later with File ▸ Import Favorites from Finder…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("finder-import.later")
            Spacer(minLength: 0)
            HStack {
                Button("Not Now") { FinderImportWindowController.shared.window?.performClose(nil) }
                    .accessibilityIdentifier("finder-import.not-now")
                Spacer()
                Button(importTitle) { model.importTicked() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.tickedCount == 0)
                    .accessibilityIdentifier("finder-import.import")
            }
            .controlSize(.large)
            .padding(.horizontal, Self.margin)
            .padding(.bottom, 24)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(.background)
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("finder-import.root")
    }

    private var importTitle: String {
        switch model.tickedCount {
        case 0: String(localized: "Import")
        case 1: String(localized: "Import 1 Folder")
        default: String(localized: "Import \(model.tickedCount) Folders")
        }
    }
}

/// A folder: checkbox, the symbol the sidebar will show for it (never its Finder icon: drawing that reads the folder, and macOS would ask), name
/// and place.
private struct FinderImportRow: View {
    let row: FinderImport.Row
    private let model = FinderImport.shared

    var body: some View {
        Toggle(isOn: Binding(get: { row.isTicked }, set: { model.setTicked($0, row.id) })) {
            HStack(spacing: 8) {
                Image(systemName: model.symbol(of: row))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(row.folder.title)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 12)
                Text(model.place(of: row))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.folder.path)
            }
            .padding(.leading, 4)
            .contentShape(.rect)
        }
        .toggleStyle(.checkbox)
        .accessibilityIdentifier("finder-import.row:\(row.folder.path)")
    }
}
