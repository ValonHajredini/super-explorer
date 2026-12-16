import AppKit
import ApplicationServices
import SuperExplorerCore

/// Where the double-clicks come from, behind a seam: the real one is an event tap, under e2e the test says what was clicked.
protocol DesktopClickSource: AnyObject {
    /// May the app see clicks before Finder does (Accessibility)?
    var isAllowed: Bool { get }
    /// Shows the system's question, which also puts the app into the list in System Settings.
    func ask()
    /// Start / stop. `onFolder` gets the folder and where it was clicked (window-server coordinates).
    func start(onFolder: @escaping @MainActor (String, CGPoint) -> Void) -> Bool
    func stop()
}

/// The real source: an event tap on left mouse-down / -up (X20).
///
/// **It sits in the path of every click on this Mac, so it must never wait.** The tap has a thread of its own (a busy main thread does
/// not hold clicks up), its callback only takes a lock, and everything slow — which window is there, what Finder says is under the pointer,
/// the disk — happens on `lookUpQueue` between the first click and the second. No answer in time = the click is Finder's.
nonisolated final class DesktopClickTap: DesktopClickSource, @unchecked Sendable {
    private let lock = NSLock()
    private var planner = DesktopClickPlanner()
    private var onFolder: (@MainActor (String, CGPoint) -> Void)?
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    private let lookUpQueue = DispatchQueue(label: "app.superexplorer.desktop-click", qos: .userInteractive)

    var isAllowed: Bool { AXIsProcessTrusted() }

    func ask() {
        // the constant's name is `kAXTrustedCheckOptionPrompt`, a global variable Swift 6 does not let us read
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func start(onFolder: @escaping @MainActor (String, CGPoint) -> Void) -> Bool {
        stop()
        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue) | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<DesktopClickTap>.fromOpaque(info).takeUnretainedValue().handle(type, event)
        }
        // `self` is the app's one tap and lives as long as the app (`FinderTakeover` owns it), so the unretained pointer stays good
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        else { return false }
        lock.withLock {
            self.port = port
            self.onFolder = onFolder
            planner = DesktopClickPlanner()
        }
        let box = TapParts(port: port, source: source)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let loop = CFRunLoopGetCurrent()
            lock.withLock { runLoop = loop }
            CFRunLoopAddSource(loop, box.source, .commonModes)
            ready.signal()
            CFRunLoopRun()   // until `stop`
        }
        thread.name = "app.superexplorer.desktop-click"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    func stop() {
        let (port, loop) = lock.withLock {
            defer { (self.port, runLoop, onFolder) = (nil, nil, nil) }
            return (self.port, runLoop)
        }
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let loop { CFRunLoopStop(loop) }
    }

    /// On the tap's thread.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // on again — unless the permission is gone: then the tap must stay off (`FinderTakeover` hears of it and stops it)
            if AXIsProcessTrusted(), let port = lock.withLock({ port }) { CGEvent.tapEnable(tap: port, enable: true) }
            return pass
        case .leftMouseUp:
            switch lock.withLock({ planner.mouseUp() }) {
            case .pass: return pass
            case .endOnIcon(let icon): return Self.asClickOnIcon(event, icon)
            case .swallow: return nil
            }
        case .leftMouseDown:
            let point = event.location
            let count = Int(event.getIntegerValueField(.mouseEventClickState))
            let plain = event.flags.isDisjoint(with: [.maskCommand, .maskAlternate, .maskShift, .maskControl])
            let verdict = lock.withLock { planner.mouseDown(clickCount: count, x: point.x, y: point.y, plain: plain) }
            FinderTakeover.trace("mouse-down \(count) at \(Int(point.x)),\(Int(point.y)) plain \(plain): \(verdict)")
            switch verdict {
            case .pass: return pass
            case .swallow: return nil
            case .passAndLookUp(let token):
                lookUpQueue.async { [self] in
                    let hit = Self.desktopFolder(at: point)
                    lock.withLock { planner.found(hit, token: token) }
                }
                return pass
            case .take(let path, let icon):
                let action = lock.withLock { onFolder }
                DispatchQueue.main.async { MainActor.assumeIsolated { action?(path, point) } }
                return icon.map { Self.asClickOnIcon(event, $0) }
            }
        default: return pass
        }
    }

    /// The second click as Finder sees it after a first click on the name: one plain click on the folder's icon (see
    /// `DesktopClickVerdict.take`). The event's flags are never touched.
    private static func asClickOnIcon(_ event: CGEvent, _ icon: DesktopPoint) -> Unmanaged<CGEvent> {
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.location = CGPoint(x: icon.x, y: icon.y)
        return Unmanaged.passUnretained(event)
    }

    // MARK: what is under the pointer (on `lookUpQueue`)

    /// The plain folder of the Desktop at `point`, `nil` for anything else.
    static func desktopFolder(at point: CGPoint) -> DesktopFolderHit? {
        // an ordinary window lies there: not the Desktop. Asked of the window server first, so no other app is ever queried (a browser
        // switches its whole accessibility tree on when it is)
        guard !isCoveredByWindow(point) else {
            FinderTakeover.trace("look-up: a window lies there")
            return nil
        }
        let started = Date()
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var found: AXUIElement?
        let hit = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found)
        guard hit == .success, let item = found else {
            FinderTakeover.trace("look-up: nothing found (\(hit.rawValue)), \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            return nil
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(item, &pid) == .success,
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == SystemFinderBridge.finderBundleID,
            let url = value(item, kAXURLAttribute) as? URL, url.isFileURL,
            // the Desktop's "window" is a scroll area, a real Finder window an AXWindow
            let window = element(item, kAXWindowAttribute), value(window, kAXRoleAttribute) as? String == kAXScrollAreaRole
        else {
            FinderTakeover.trace("look-up: no item of the Desktop (\(value(item, kAXRoleAttribute) as? String ?? "?")), \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            return nil
        }
        // several items selected: Finder opens all of them
        if let parent = element(item, kAXParentAttribute), let selected = value(parent, kAXSelectedChildrenAttribute) as? [AnyObject], selected.count > 1 {
            return nil
        }
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
            DesktopClickPlanner.opensHere(
                path: url.path, isDirectory: values.isDirectory == true, isPackage: values.isPackage == true,
                isInstallerDisk: DiskImage.isInstallerDisk(url.path))
        else {
            FinderTakeover.trace("look-up: \(url.path) is no plain folder")
            return nil
        }
        // its frame is its icon (`DesktopFolderHit.make`)
        var icon = CGRect.zero
        guard let frame = value(item, "AXFrame"), CFGetTypeID(frame) == AXValueGetTypeID(), AXValueGetValue(frame as! AXValue, .cgRect, &icon),
            let hit = DesktopFolderHit.make(
                path: url.path, iconFrame: (icon.minX, icon.minY, icon.width, icon.height), click: DesktopPoint(x: point.x, y: point.y))
        else {
            FinderTakeover.trace("look-up: \(url.path) has no usable frame (\(icon))")
            return nil
        }
        FinderTakeover.trace(
            "a folder of the Desktop is under the pointer: \(url.path), on its \(hit.firstClickOnIcon ? "icon" : "name"), \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return hit
    }

    private static func isCoveredByWindow(_ point: CGPoint) -> Bool {
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        return list.contains { info in
            guard info[kCGWindowLayer as String] as? Int == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds)
            else { return false }
            return rect.contains(point)
        }
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// Core Foundation objects handed to the tap's thread once, at the start.
    private struct TapParts: @unchecked Sendable {
        let port: CFMachPort
        let source: CFRunLoopSource
    }
}

/// `SE_E2E=1`: no event tap, no permission; the test says what was double-clicked (`finder-takeover.e2e`, op `desktop-click`).
final class FakeDesktopClicks: DesktopClickSource {
    var isAllowed = false
    private(set) var asks = 0
    private(set) var isRunning = false
    /// Clicks that were left to Finder.
    private(set) var passed = 0
    private var onFolder: (@MainActor (String, CGPoint) -> Void)?
    private var planner = DesktopClickPlanner()

    func ask() { asks += 1 }

    func start(onFolder: @escaping @MainActor (String, CGPoint) -> Void) -> Bool {
        guard isAllowed else { return false }
        self.onFolder = onFolder
        isRunning = true
        return true
    }

    func stop() {
        onFolder = nil
        isRunning = false
    }

    /// A double-click on the Desktop item at `path`, through the same rules as a real one.
    func doubleClick(_ path: String, plain: Bool) {
        guard isRunning else {
            passed += 1
            return
        }
        if case .passAndLookUp(let token) = planner.mouseDown(clickCount: 1, x: 100, y: 100, plain: plain) {
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            let here = DesktopClickPlanner.opensHere(
                path: path, isDirectory: !exists || isDirectory.boolValue, isPackage: NSWorkspace.shared.isFilePackage(atPath: path),
                isInstallerDisk: false)
            planner.found(here ? DesktopFolderHit(path: path, icon: DesktopPoint(x: 100, y: 100), firstClickOnIcon: true) : nil, token: token)
        }
        _ = planner.mouseUp()
        if case .take(let folder, _) = planner.mouseDown(clickCount: 2, x: 101, y: 100, plain: plain) {
            onFolder?(folder, CGPoint(x: 100, y: 100))
        } else {
            passed += 1
        }
        _ = planner.mouseUp()
    }
}
