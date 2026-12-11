import Foundation

extension SuperExplorerApp {
    /// The Tags… popover that is open (File ▸ Tags… draws one) as an `overlay(_:)` window — G1's seam for windows that are not a
    /// browser window; the number comes from the tags test state. Real mouse and key events go to it like they go to the window.
    public func tagsPopover() async throws -> OverlayWindow {
        let number = try await state().feature("tags")["popover"]["windowNumber"].int ?? 0
        guard number != 0 else { throw E2EError.notFound("the Tags… popover is not open") }
        return overlay(number)
    }

    public func popoverElement(identifier: String) async throws -> UIElement? { try await tagsPopover().element(identifier: identifier) }

    public func popoverClick(identifier: String, count: Int = 1) async throws { try await tagsPopover().click(identifier: identifier, count: count) }

    /// A keystroke for the popover's first responder: `"return"`, `"delete"`, `"a"`.
    public func popoverKey(_ spec: String) async throws { try await tagsPopover().key(spec) }

    public func popoverType(_ text: String) async throws { try await tagsPopover().type(text) }

    /// The open popover, rendered by AppKit in the app (a popover is a transparent window with a shaped edge: the compositor capture of
    /// it carries garbage in the corners) → `docs/screenshots/<name>.png`.
    @discardableResult
    public func popoverScreenshot(_ name: String) async throws -> URL {
        let number = try await state().feature("tags")["popover"]["windowNumber"].int ?? 0
        return try await screenshot(name, overlay: number, method: .inProcess)
    }
}
