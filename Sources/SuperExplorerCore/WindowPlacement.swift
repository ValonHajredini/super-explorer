import Foundation

/// Where a restored (or new) window goes. Pure geometry over rectangles in AppKit screen coordinates (origin bottom-left),
/// so "a frame on an unplugged display moves onto a visible screen" is unit-tested without a display.
///
/// `screens` are the visible frames (menu bar and Dock taken out) of the displays that are connected now, the primary one
/// first — `NSScreen.screens.map(\.visibleFrame)`.
public enum WindowPlacement {
    /// The height of the strip that must stay reachable: title bar + toolbar, the part the user grabs to move a window.
    public static let grabHeight: Double = 52
    /// How much of that strip must be on a screen for the window to count as reachable.
    public static let grabWidth: Double = 160
    /// How far each cascaded window moves down and to the right.
    public static let cascadeStep: Double = 22

    /// The frame to give a window that was saved at `saved`.
    ///
    /// - A frame whose grab strip is on a connected screen stays where it is (the same display, if it is still there), only
    ///   shrunk to fit that screen and kept under the menu bar.
    /// - A frame that is nowhere on the connected screens (its display is gone, or the arrangement changed) is centred on
    ///   the primary screen, shrunk to fit it, and cascaded by `cascadeIndex` so several such windows do not stack exactly.
    public static func place(
        _ saved: SessionFrame, screens: [SessionFrame], minSize: (width: Double, height: Double) = (640, 400), cascadeIndex: Int = 0
    ) -> SessionFrame {
        guard let primary = screens.first else { return saved }
        guard saved.isUsable else { return centered(width: 1100, height: 700, in: primary, minSize: minSize, cascadeIndex: cascadeIndex) }
        if let screen = reachableScreen(for: saved, in: screens) {
            return fit(saved, in: screen, minSize: minSize)
        }
        return centered(width: saved.width, height: saved.height, in: primary, minSize: minSize, cascadeIndex: cascadeIndex)
    }

    /// The screen whose visible frame holds most of the window's grab strip, if it holds enough to grab it.
    public static func reachableScreen(for frame: SessionFrame, in screens: [SessionFrame]) -> SessionFrame? {
        let strip = SessionFrame(
            x: frame.x, y: frame.maxY - min(grabHeight, frame.height), width: frame.width, height: min(grabHeight, frame.height))
        var best: (screen: SessionFrame, area: Double)?
        for screen in screens {
            let w = min(strip.maxX, screen.maxX) - max(strip.minX, screen.minX)
            let h = min(strip.maxY, screen.maxY) - max(strip.minY, screen.minY)
            guard w >= min(grabWidth, frame.width), h >= min(24, strip.height) else { continue }
            if best == nil || w * h > best!.area { best = (screen, w * h) }
        }
        return best?.screen
    }

    /// `frame` shrunk to the screen's size and its top kept at or under the screen's top edge.
    private static func fit(_ frame: SessionFrame, in screen: SessionFrame, minSize: (width: Double, height: Double)) -> SessionFrame {
        var f = frame
        f.width = max(min(f.width, screen.width), min(minSize.width, screen.width))
        f.height = max(min(f.height, screen.height), min(minSize.height, screen.height))
        // the title bar must not hide under the menu bar: the top edge stays at or below the screen's visible top
        if f.maxY > screen.maxY { f.y = screen.maxY - f.height }
        return f
    }

    private static func centered(
        width: Double, height: Double, in screen: SessionFrame, minSize: (width: Double, height: Double), cascadeIndex: Int
    ) -> SessionFrame {
        let w = max(min(width, screen.width), min(minSize.width, screen.width))
        let h = max(min(height, screen.height), min(minSize.height, screen.height))
        var f = SessionFrame(x: screen.x + (screen.width - w) / 2, y: screen.y + (screen.height - h) / 2, width: w, height: h)
        if cascadeIndex > 0 { f = cascaded(f, steps: cascadeIndex, in: screen) }
        return f
    }

    /// `frame` moved `steps` cascade steps down and to the right, wrapping back to the screen's top-left corner when the
    /// window would leave the screen.
    public static func cascaded(_ frame: SessionFrame, steps: Int = 1, in screen: SessionFrame) -> SessionFrame {
        var f = frame
        for _ in 0..<max(steps, 0) {
            let next = SessionFrame(x: f.x + cascadeStep, y: f.y - cascadeStep, width: f.width, height: f.height)
            if next.maxX <= screen.maxX, next.minY >= screen.minY {
                f = next
            } else {
                // wrapped: back to the top-left of the screen
                f = SessionFrame(x: screen.minX + cascadeStep, y: screen.maxY - f.height - cascadeStep, width: f.width, height: f.height)
                if f.minY < screen.minY { f.y = screen.minY }
            }
        }
        return f
    }
}
