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
    fileprivate func sendDrag(_ base: [String: Any], modifiers: [Modifier], steps: Int, window: Int?) async throws {
        var params = base
        params["modifiers"] = modifiers.map(\.rawValue)
        params["steps"] = steps
        if let window { params["window"] = window }
        _ = try await driverRequest("drag", params)
    }
}
