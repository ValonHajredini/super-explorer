import Foundation

/// **A folder on the Desktop opens here without Finder's window (X20).** The takeover (X8) can only act once Finder has opened a window.
/// With the Accessibility permission the app sees the double-click first: the first click looks up what is under the pointer, the second
/// one — on a plain folder of the Desktop — never reaches Finder as a double-click and the folder opens here. These are the rules; the feature
/// (`Features/FinderTakeover/DesktopClickTap`) only feeds them.
///
/// **In doubt the click goes to Finder**, and the takeover handles the window that opens: no answer yet, another spot, a key held, anything
/// that is not a plain folder.

/// What to do with a mouse-down.
public enum DesktopClickVerdict: Equatable, Sendable {
    /// Finder (or whoever is under the pointer) gets it.
    case pass
    /// It gets it too, and what lies under the pointer is worth looking up; hand the answer to `found(_:token:)`.
    case passAndLookUp(token: Int)
    /// Open this folder. What Finder gets in the second click's place depends on where the FIRST click was (all measured on macOS 27.2):
    /// - **on the icon** (`clickIcon == nil`): nothing. The folder stays selected, as after any click.
    /// - **on the name**: one plain click on the middle of the icon (`clickIcon`). With no second click at all Finder takes the first one
    ///   for a slow click on a selected item's name and starts renaming the folder; a click on the icon ends that and changes nothing else.
    ///
    /// What does NOT work: a second click with ⌘ (it stops the rename too, but an event that carries a modifier nobody holds leaves the
    /// whole session believing ⌘ is down until the key is really pressed), a click on the icon after a first click ON the icon or a triple
    /// click (Finder tells a double-click by time and place itself and opens the folder), deselecting the item through accessibility (it
    /// is renamed all the same).
    case take(path: String, clickIcon: DesktopPoint?)
    /// Nobody gets it, and there is nothing to do (a third click right after a taken double-click).
    case swallow
}

/// A point in window-server coordinates (origin top-left of the primary display, y down), as mouse events carry it.
public struct DesktopPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// A plain folder of the Desktop under a click.
public struct DesktopFolderHit: Equatable, Sendable {
    public var path: String
    /// The middle of its icon.
    public var icon: DesktopPoint
    /// The click was on the icon; `false` = on the name.
    public var firstClickOnIcon: Bool

    public init(path: String, icon: DesktopPoint, firstClickOnIcon: Bool) {
        self.path = path
        self.icon = icon
        self.firstClickOnIcon = firstClickOnIcon
    }

    /// How far from the middle of the icon a click on the NAME must be for the click that is sent to the icon not to look like its
    /// double-click to Finder.
    public static let nameDistance: Double = 12

    /// From Finder's accessibility frame of the item — which is its ICON, wherever the name is drawn and wherever in the item the click
    /// was (measured: 64 × 64 at the icon's place for a 64-point icon, for clicks on the icon and on both lines of the name). `nil` when
    /// the frame cannot be the item under the click, or the click is neither on the icon nor clearly away from its middle.
    public static func make(path: String, iconFrame f: (x: Double, y: Double, width: Double, height: Double), click: DesktopPoint) -> DesktopFolderHit? {
        guard f.width >= 8, f.height >= 8, f.width <= 1024, f.height <= 1024 else { return nil }
        let middle = DesktopPoint(x: f.x + f.width / 2, y: f.y + f.height / 2)
        let onIcon = click.x >= f.x && click.x <= f.x + f.width && click.y >= f.y && click.y <= f.y + f.height
        let dx = abs(click.x - middle.x), dy = abs(click.y - middle.y)
        guard dx <= f.width / 2 + 400, dy <= f.height / 2 + 200 else { return nil }   // a name is beside or below its icon, not across the screen
        if !onIcon, max(dx, dy) < nameDistance { return nil }
        return DesktopFolderHit(path: path, icon: middle, firstClickOnIcon: onIcon)
    }
}

/// What to do with a mouse-up: it must match its mouse-down.
public enum DesktopClickUp: Equatable, Sendable {
    case pass
    /// The end of a taken double-click that went to the icon: there too.
    case endOnIcon(DesktopPoint)
    case swallow
}

public struct DesktopClickPlanner: Equatable, Sendable {
    /// How far (points, each way) the second click may be from the first.
    public static let slop: Double = 6

    private var token = 0
    private var firstX = 0.0
    private var firstY = 0.0
    private var folder: DesktopFolderHit?
    private var tookThisSeries = false
    private var up = DesktopClickUp.pass

    public init() {}

    /// Forget the series in progress, but never take a token back: an answer to a look-up that was asked before the tap was
    /// stopped and started again (it can still be on its way, through the main thread) must not match a click after the restart.
    public mutating func reset() {
        self = DesktopClickPlanner(token: token)
    }

    private init(token: Int) { self.token = token }

    /// `clickCount` as the system counts it (1, 2, 3…); `plain` = no ⌘ ⌥ ⇧ ⌃ held (⌥ keeps a folder in Finder, the others are Finder's own).
    public mutating func mouseDown(clickCount: Int, x: Double, y: Double, plain: Bool) -> DesktopClickVerdict {
        up = .pass
        if clickCount <= 1 {
            token += 1
            folder = nil
            tookThisSeries = false
            (firstX, firstY) = (x, y)
            return plain ? .passAndLookUp(token: token) : .pass
        }
        if tookThisSeries {
            up = .swallow
            return .swallow
        }
        guard clickCount == 2, plain, let hit = folder, abs(x - firstX) <= Self.slop, abs(y - firstY) <= Self.slop else { return .pass }
        folder = nil
        tookThisSeries = true
        let icon = hit.firstClickOnIcon ? nil : hit.icon
        up = icon.map { .endOnIcon($0) } ?? .swallow
        return .take(path: hit.path, clickIcon: icon)
    }

    /// The look-up of the first click is done: the plain folder of the Desktop under it, or `nil`. An answer to an older click is ignored.
    public mutating func found(_ hit: DesktopFolderHit?, token: Int) {
        guard token == self.token, !tookThisSeries else { return }
        folder = hit
    }

    public mutating func mouseUp() -> DesktopClickUp {
        defer { up = .pass }
        return up
    }

    /// Is the item one that opens here? Packages, files, aliases and links stay with Finder (the takeover still sees a window they
    /// open), and so do the Trash and an installer disk (X15).
    public static func opensHere(path: String, isDirectory: Bool, isPackage: Bool, isInstallerDisk: Bool) -> Bool {
        path.hasPrefix("/") && isDirectory && !isPackage && !isInstallerDisk && !TakeoverPlanner.isTrash(path)
    }
}

extension WindowPlacement {
    /// Where the window of a folder double-clicked on the Desktop opens: on the display that was clicked. Beside our front window
    /// (`source`) when that is on this display, as any new window; else that window's size, centred on the clicked display.
    /// Everything in AppKit screen coordinates; `screens` = visible frames, `clicked` = the visible frame of the clicked display.
    public static func forDesktopClick(
        source: SessionFrame?, clicked: SessionFrame, preferred: (width: Double, height: Double), minSize: (width: Double, height: Double) = (640, 400)
    ) -> SessionFrame {
        if let source, source.isUsable {
            let midX = source.x + source.width / 2, midY = source.y + source.height / 2
            if midX >= clicked.minX, midX <= clicked.maxX, midY >= clicked.minY, midY <= clicked.maxY {
                return newWindow(beside: source, in: clicked, preferred: preferred, minSize: minSize)
            }
        }
        let wanted = source.flatMap { $0.isUsable ? (width: $0.width, height: $0.height) : nil } ?? preferred
        let size = newWindowSize(preferred: wanted, screen: clicked, minSize: minSize)
        return SessionFrame(
            x: clicked.x + (clicked.width - size.width) / 2, y: clicked.y + (clicked.height - size.height) / 2, width: size.width, height: size.height)
    }
}
