import Foundation

extension SuperExplorerApp {
    /// Save one window that is not a browser window — the About panel, a Get Info window, a popover (`overlay(_:)`'s window number,
    /// which the feature's test state reports) — to `docs/screenshots/<name>.png`. Like `screenshot`: the compositor capture by default
    /// (the only picture with Liquid Glass), the driver's flat render when that fails; `lastScreenshotMethod` says which one you got.
    @discardableResult
    public func screenshot(_ name: String, overlay windowNumber: Int, method: ScreenshotMethod = .compositor, scale: Int = 2) async throws -> URL {
        let url = Paths.repoRoot.appendingPathComponent("docs/screenshots/\(name).png")
        let answer = try await driverRequest(
            "screenshot", ["path": url.path, "method": method.rawValue, "windowNumber": windowNumber, "scale": scale])
        noteScreenshot(answer)
        return url
    }
}

extension SuperExplorerApp.OverlayWindow {
    /// The same picture from the handle `app.overlay(number)` gives: `app.screenshot(name, overlay: number)`.
    @discardableResult
    public func screenshot(_ name: String, method: SuperExplorerApp.ScreenshotMethod = .compositor, scale: Int = 2) async throws -> URL {
        try await app.screenshot(name, overlay: number, method: method, scale: scale)
    }
}
