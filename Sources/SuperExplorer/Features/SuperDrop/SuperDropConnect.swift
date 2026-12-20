import AppKit
import SuperExplorerCore

/// NB12 (rule book §19.4): "Connect to Computer by Address…" — one field, an address typed or pasted. The computer is asked for its hello on an ordinary
/// line (§8); it is put on the map only when it answers as a Super Drop computer and this Mac does not block it. The other computer still decides what
/// it shows to a stranger: a computer that hides or limits answers `error busy`, and the sheet says so.
@MainActor @Observable
final class SuperDropConnect {
    static let shared = SuperDropConnect()
    private init() {}

    /// The address being tried (the map says "Connecting to …").
    private(set) var connecting: String?
    /// What the sheet last asked and what came of it (test state).
    private(set) var asks = 0
    private(set) var lastAddress: String?
    private(set) var lastResult: String?
    private(set) var lastError: String?
    private(set) var sheetShown = false

    /// The command's way in: Super Drop is started (the person asked for it), then the sheet.
    static func begin() {
        SuperDropService.shared.start()
        present()
    }

    /// The sheet on the window that shows the map (any browser window when the map is not up).
    static func present(address: String = "", error: String? = nil) { shared.showSheet(address: address, error: error) }

    private func showSheet(address: String, error: String?) {
        guard let window = AppServices.shared.windows.focused?.window ?? NSApp.windows.first(where: { $0.isVisible && $0.windowController is BrowserWindowController }) else { return }
        guard window.attachedSheet == nil else { return }
        asks += 1
        let alert = NSAlert()
        alert.messageText = String(localized: "Connect to a Computer by Address")
        alert.informativeText = error
            ?? String(localized: "Type the address shown under the other computer’s name in Super Drop, for example 192.168.1.23 or office.local.")
        let field = NSTextField(string: address)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        field.placeholderString = String(localized: "192.168.1.23")
        Self.identify(field, "superdrop.connect.field")
        field.setAccessibilityLabel(String(localized: "Address"))
        alert.accessoryView = field
        let connect = alert.addButton(withTitle: String(localized: "Connect"))
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        Self.identify(connect, "superdrop.connect.confirm")
        Self.identify(cancel, "superdrop.connect.cancel")
        if let error { lastError = error }
        let watcher = AddressWatcher(field: field, button: connect)
        alert.window.initialFirstResponder = field
        sheetShown = true
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                withExtendedLifetime(watcher) {}
                alert.window.orderOut(nil)
                self?.sheetShown = false
                guard response == .alertFirstButtonReturn else { return }
                let typed = field.stringValue
                DispatchQueue.main.async { self?.attempt(typed) }
            }
        }
        DispatchQueue.main.async { alert.window.makeFirstResponder(field) }
    }

    /// Try an address (what the sheet's Connect does; the command `superdrop.connect-to` runs it with a given text).
    func attempt(_ text: String) {
        let service = SuperDropService.shared
        guard let parsed = SuperDropTypedAddress.parse(text) else {
            record(text, nil, error: SuperDropConnectText.notAnAddress)
            return Self.present(address: text, error: SuperDropConnectText.notAnAddress)
        }
        lastAddress = parsed.fullText
        connecting = parsed.text
        service.connect(typed: text) { [weak self] outcome in
            guard let self else { return }
            connecting = nil
            switch outcome {
            case .added(let name), .alreadyOnMap(let name):
                _ = name
                lastResult = "added"
                lastError = nil
                if let id = service.typedBook.entries.first(where: { $0.address == parsed.text })?.id { service.select(id) }
            case .failed(let words):
                lastResult = "failed"
                lastError = words
                SuperDropConnect.present(address: text, error: words)
            }
        }
    }

    private func record(_ text: String, _ result: String?, error: String) {
        lastAddress = text
        lastResult = "failed"
        lastError = error
    }

    private static func identify(_ control: NSControl, _ identifier: String) {
        control.setAccessibilityIdentifier(identifier)
        control.cell?.setAccessibilityIdentifier(identifier)
    }
}

/// Keeps Connect dimmed while the field is empty.
private final class AddressWatcher: NSObject {
    private let field: NSTextField
    private let button: NSButton

    init(field: NSTextField, button: NSButton) {
        self.field = field
        self.button = button
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSControl.textDidChangeNotification, object: field)
        changed()
    }

    @objc private func changed() { button.isEnabled = !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty }
}
