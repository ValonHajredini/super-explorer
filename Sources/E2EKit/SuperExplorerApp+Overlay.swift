import Foundation

extension SuperExplorerApp {
    /// A window of the app that is not a browser window — a popover or a panel (G1's group popover) — by the window number the app's
    /// test state reports. Everything acts on THAT window: its accessibility tree, a real click or key event in it.
    ///
    ///     let number = try await app.state().feature("groups")["popover"]["windowNumber"].int
    ///     try await app.overlay(number).click(identifier: "groups.ungroup")
    public nonisolated func overlay(_ windowNumber: Int) -> OverlayWindow { OverlayWindow(app: self, number: windowNumber) }

    public struct OverlayWindow: Sendable {
        let app: SuperExplorerApp
        public let number: Int

        /// The window's accessibility tree, flattened depth-first (frames are in this window's own coordinates, origin top-left).
        public func elements(verbose: Bool = false) async throws -> [UIElement] {
            try await app.driverRequest("elements", ["windowNumber": number, "verbose": verbose]).array.map(UIElement.init)
        }

        public func element(identifier: String) async throws -> UIElement? {
            try await elements().first { $0.identifier == identifier }
        }

        /// A real mouse click at the element's centre (waits for the element to exist).
        public func click(identifier: String? = nil, label: String? = nil, role: String? = nil, button: Button = .left, count: Int = 1) async throws {
            var params: [String: Any] = ["windowNumber": number, "button": button.rawValue, "count": count]
            if let identifier { params["identifier"] = identifier }
            if let label { params["label"] = label }
            if let role { params["role"] = role }
            _ = try await app.driverRequest("click", params)
        }

        /// The element's own accessibility press (what VoiceOver's activate does).
        public func press(identifier: String? = nil, label: String? = nil, role: String? = nil) async throws {
            var params: [String: Any] = ["windowNumber": number]
            if let identifier { params["identifier"] = identifier }
            if let label { params["label"] = label }
            if let role { params["role"] = role }
            _ = try await app.driverRequest("press", params)
        }

        /// The lines of the pop-up button with this identifier (a separator is "-"); with `pick` chooses that line, as choosing it in
        /// the open menu would (the menu itself is not popped up: tracking is modal).
        @discardableResult
        public func popUp(identifier: String, pick: String? = nil) async throws -> [String] {
            var params: [String: Any] = ["windowNumber": number, "identifier": identifier]
            if let pick { params["pick"] = pick }
            return try await app.driverRequest("popUp", params)["titles"].strings
        }

        @discardableResult
        public func key(_ spec: String) async throws -> String {
            try await app.driverRequest("key", ["windowNumber": number, "key": spec])["via"].string ?? ""
        }

        public func type(_ text: String) async throws {
            _ = try await app.driverRequest("type", ["windowNumber": number, "text": text])
        }

        /// Poll until an element with this identifier exists in the window; returns it.
        @discardableResult
        public func waitForElement(identifier: String, timeout: TimeInterval = 5) async throws -> UIElement {
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                if let found = try await element(identifier: identifier) { return found }
                if Date() > deadline { throw E2EError.timeout("\(identifier) in the window \(number) (\(timeout)s)") }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}
