import Foundation

extension SuperExplorerApp {
    /// A real left-button drag: mouse-down at `from`, dragged events along the line, mouse-up at `to`. Points are window
    /// coordinates (origin top-left, points — the space `elements` frames and `click(x:y:)` use). `modifiers` are held
    /// through the whole drag (`[.opt]` to ⌥-drag).
    public func drag(
        fromX: Double, fromY: Double, toX: Double, toY: Double, modifiers: [Modifier] = [], steps: Int = 8, window: Int? = nil
    ) async throws {
        try await sendDrag(
            ["from": ["x": fromX, "y": fromY], "to": ["x": toX, "y": toY]], modifiers: modifiers, steps: steps, window: window)
    }

    /// Drag from the centre of one element to a point.
    public func drag(
        fromIdentifier: String, toX: Double, toY: Double, modifiers: [Modifier] = [], steps: Int = 8, window: Int? = nil
    ) async throws {
        try await sendDrag(["fromIdentifier": fromIdentifier, "to": ["x": toX, "y": toY]], modifiers: modifiers, steps: steps, window: window)
    }

    /// Drag from the centre of one element to the centre of another.
    public func drag(
        fromIdentifier: String, toIdentifier: String, modifiers: [Modifier] = [], steps: Int = 8, window: Int? = nil
    ) async throws {
        try await sendDrag(["fromIdentifier": fromIdentifier, "toIdentifier": toIdentifier], modifiers: modifiers, steps: steps, window: window)
    }
}

extension SuperExplorerApp {
    /// A point in a window (`x`, `y`, window coordinates, origin top-left) or an element's centre — the ends of a `drag`.
    public enum DragPoint: Sendable {
        case point(x: Double, y: Double)
        case element(identifier: String)

        fileprivate var json: [String: Any] {
            switch self {
            case .point(let x, let y): return ["x": x, "y": y]
            case .element(let identifier): return ["identifier": identifier]
            }
        }
    }

    /// The same drag with both ends given as `DragPoint`s. `pressEscape`: Esc goes down just before the release (cancels a selection
    /// rectangle). `screenshotWhileDown`: save `docs/screenshots/<name>.png` while the button is still down at `to` — the picture
    /// of a selection rectangle, which is gone the moment the button is released (`lastScreenshotMethod` says how it was taken,
    /// `nil` if it could not be).
    public func drag(
        from: DragPoint, to: DragPoint, modifiers: [Modifier] = [], steps: Int = 8, pressEscape: Bool = false,
        screenshotWhileDown: String? = nil, window: Int? = nil
    ) async throws {
        var params: [String: Any] = ["from": from.json, "to": to.json]
        if let name = screenshotWhileDown { params["capture"] = Paths.repoRoot.appendingPathComponent("docs/screenshots/\(name).png").path }
        try await sendDrag(params, modifiers: modifiers, steps: steps, window: window, escape: pressEscape)
    }
}

extension SuperExplorerApp {
    fileprivate func sendDrag(_ base: [String: Any], modifiers: [Modifier], steps: Int, window: Int?, escape: Bool = false) async throws {
        var params = base
        if escape { params["escape"] = true }
        params["modifiers"] = modifiers.map(\.rawValue)
        params["steps"] = steps
        if let window { params["window"] = window }
        let answer = try await driverRequest("drag", params)
        if params["capture"] != nil { noteScreenshot(answer["capture"]) }
    }
}
