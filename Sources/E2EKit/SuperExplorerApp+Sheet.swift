import Foundation

/// The sheet a window shows (LB1's "Apps for …" setup sheet). The driver's normal commands act on the window itself; with
/// `"sheet": true` they act on the sheet attached to it: its own accessibility tree, its own clicks, keys and screenshot.
extension SuperExplorerApp {
    /// The sheet's accessibility tree (empty when the window shows no sheet).
    public func sheetElements(window: Int? = nil) async throws -> [UIElement] {
        var params: [String: Any] = ["sheet": true]
        if let window { params["window"] = window }
        do {
            return try await driverRequest("elements", params).array.map(UIElement.init)
        } catch {
            if "\(error)".contains("shows no sheet") { return [] }
            throw error
        }
    }

    public func sheetElement(identifier: String) async throws -> UIElement? {
        try await sheetElements().first { $0.identifier == identifier }
    }

    /// Poll until the sheet has an element satisfying `predicate`; returns it.
    @discardableResult
    public func waitForSheetElement(
        timeout: TimeInterval = 5, _ description: String = "a sheet element", _ predicate: @Sendable (UIElement) -> Bool
    ) async throws -> UIElement {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let found = try await sheetElements().first(where: predicate) { return found }
            if Date() > deadline { throw E2EError.timeout("\(description) (\(timeout)s)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Poll until the window shows no sheet.
    public func waitForNoSheet(timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if try await sheetElements().isEmpty { return }
            if Date() > deadline { throw E2EError.timeout("the sheet to go (\(timeout)s)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Click an element of the sheet (by `identifier`, or `label` [+ `role`]) with a real mouse event.
    public func sheetClick(
        identifier: String? = nil, label: String? = nil, role: String? = nil, count: Int = 1, modifiers: [Modifier] = [],
        button: Button = .left, index: Int = 0, window: Int? = nil
    ) async throws {
        var params: [String: Any] = [
            "sheet": true, "count": count, "modifiers": modifiers.map(\.rawValue), "button": button.rawValue, "index": index,
        ]
        if let identifier { params["identifier"] = identifier }
        if let label { params["label"] = label }
        if let role { params["role"] = role }
        if let window { params["window"] = window }
        _ = try await driverRequest("click", params)
    }

    /// Press an element of the sheet the way VoiceOver does (a line of one of its pop-ups, which no click can reach).
    public func sheetPress(identifier: String? = nil, label: String? = nil, role: String? = nil, window: Int? = nil) async throws {
        var params: [String: Any] = ["sheet": true]
        if let identifier { params["identifier"] = identifier }
        if let label { params["label"] = label }
        if let role { params["role"] = role }
        if let window { params["window"] = window }
        _ = try await driverRequest("press", params)
    }

    /// A keystroke to the sheet (`"opt+down"`, `"return"`, `"escape"`).
    @discardableResult
    public func sheetKey(_ spec: String, window: Int? = nil) async throws -> String {
        var params: [String: Any] = ["key": spec, "sheet": true]
        if let window { params["window"] = window }
        return try await driverRequest("key", params)["via"].string ?? ""
    }

    /// Type text into the sheet's first responder.
    public func sheetType(_ text: String, window: Int? = nil) async throws {
        var params: [String: Any] = ["text": text, "sheet": true]
        if let window { params["window"] = window }
        _ = try await driverRequest("type", params)
    }

    /// Save the sheet window alone to `docs/screenshots/<name>.png` (the compositor capture of that window).
    @discardableResult
    public func sheetScreenshot(_ name: String, method: ScreenshotMethod = .compositor, scale: Int = 2) async throws -> URL {
        let url = Paths.repoRoot.appendingPathComponent("docs/screenshots/\(name).png")
        let params: [String: Any] = ["path": url.path, "scale": scale, "method": method.rawValue, "sheet": true]
        let answer = try await driverRequest("screenshot", params)
        setLastScreenshot(method: answer["method"].string.flatMap(ScreenshotMethod.init(rawValue:)), note: answer["note"].string)
        return url
    }
}
