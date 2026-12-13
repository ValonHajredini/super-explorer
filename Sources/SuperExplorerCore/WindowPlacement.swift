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
        // a frame that cannot be used is a new window's: the app's default size (`Metrics.windowSize`)
        guard saved.isUsable else { return centered(width: 1400, height: 700, in: primary, minSize: minSize, cascadeIndex: cascadeIndex) }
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

    /// How much room a brand-new window leaves around itself on a screen it would otherwise fill.
    public static let newWindowMargin: Double = 20

    /// The size of a brand-new window (no saved frame): `preferred`, shrunk to what the screen it opens on leaves (`newWindowMargin`
    /// on each side), never below `minSize` unless the screen itself is smaller. A 1,400-point default fits a 13" MacBook Air (1,470
    /// points) as it is and is cut to fit a smaller display instead of opening partly off it. `screen` = its visible frame.
    public static func newWindowSize(
        preferred: (width: Double, height: Double), screen: SessionFrame?, minSize: (width: Double, height: Double) = (640, 400)
    ) -> (width: Double, height: Double) {
        guard let screen, screen.isUsable else { return preferred }
        let roomW = max(screen.width - 2 * newWindowMargin, 0), roomH = max(screen.height - 2 * newWindowMargin, 0)
        let width = max(min(preferred.width, roomW), min(minSize.width, screen.width))
        let height = max(min(preferred.height, roomH), min(minSize.height, screen.height))
        return (width, height)
    }

    /// The frame of a new window opened from the one at `source`: cascaded from it while there is room to. A window that fills the
    /// screen (in either direction) leaves none — the new one would lie on top of it and look as if nothing had happened — so it
    /// gets a new window's own size, centred over `source`.
    public static func newWindow(
        beside source: SessionFrame, in screen: SessionFrame, preferred: (width: Double, height: Double),
        minSize: (width: Double, height: Double) = (640, 400)
    ) -> SessionFrame {
        let fillsScreen = source.width + cascadeStep > screen.width || source.height + cascadeStep > screen.height
        guard fillsScreen else { return cascaded(source, in: screen) }
        let size = newWindowSize(preferred: preferred, screen: screen, minSize: minSize)
        let x = source.x + (source.width - size.width) / 2, y = source.y + (source.height - size.height) / 2
        return SessionFrame(
            x: max(screen.minX, min(x, screen.maxX - size.width)), y: max(screen.minY, min(y, screen.maxY - size.height)),
            width: size.width, height: size.height)
    }

    /// The frame of a window that takes the place of another app's window at `frame` (X10: a folder taken over from Finder opens
    /// exactly where Finder's window was, at its size, so the window seems to turn into Super Explorer instead of a small window
    /// giving way to a bigger one somewhere else). Only a window smaller than `minSize` grows, keeping its top-left corner (the title
    /// bar stays under the pointer); then it is placed like any other frame (`place`: kept on a connected screen, shrunk to fit it).
    public static func replacing(
        _ frame: SessionFrame, screens: [SessionFrame], minSize: (width: Double, height: Double) = (640, 400)
    ) -> SessionFrame {
        guard frame.isUsable else { return place(frame, screens: screens, minSize: minSize) }
        var f = frame
        let top = f.maxY
        f.width = max(f.width, minSize.width)
        f.height = max(f.height, minSize.height)
        f.y = top - f.height
        return place(f, screens: screens, minSize: minSize)
    }

    /// A window-server rectangle (`CGWindowListCopyWindowInfo`'s `kCGWindowBounds`: origin at the top-left of the primary display,
    /// y downwards) in AppKit screen coordinates (origin at the bottom-left of the primary display, y upwards). `primaryHeight` is the
    /// height of the primary display's frame (`NSScreen.screens[0].frame.height`).
    public static func appKitFrame(fromWindowServer rect: SessionFrame, primaryHeight: Double) -> SessionFrame {
        SessionFrame(x: rect.x, y: primaryHeight - rect.y - rect.height, width: rect.width, height: rect.height)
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
