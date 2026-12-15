import AppKit
import SuperExplorerCore

/// X20: the part of the takeover that needs no Finder window. It runs while the takeover's checkbox is ticked and the app is allowed in
/// Accessibility; without the permission everything works as before (Finder's window shows first).
extension FinderTakeover {
    /// Start or stop to match the checkbox and the permission. Never asks.
    func syncDesktopClicks() {
        let allowed = desktopClicks.isAllowed
        if seesDesktopClicks != allowed { seesDesktopClicks = allowed }
        let wanted = isEnabled && allowed
        guard wanted != catchesDesktopClicks else { return }
        if wanted {
            catchesDesktopClicks = desktopClicks.start { [weak self] path, point in self?.openFromDesktop(path, clickedAt: point) }
        } else {
            desktopClicks.stop()
            catchesDesktopClicks = false
        }
        Self.trace("desktop clicks: \(catchesDesktopClicks ? "on" : "off")")
    }

    /// The button in Settings: the system's question (it also puts the app into the list).
    func askForDesktopClicks() {
        desktopClicks.ask()
        syncDesktopClicks()
    }

    /// The double-click was kept from Finder: the folder opens here, on the display that was clicked.
    private func openFromDesktop(_ path: String, clickedAt point: CGPoint) {
        Self.trace("double-click on \(path) taken before Finder")
        guard planner.shouldOpen(path, now: Date()) else { return }
        desktopOpened.append(path)
        let url = PathUtil.url(path)
        OpenFromOutside.shared.receive(
            [url], inNewWindow: true, replacing: ReplacedWindow(number: 0, frame: frameForClick(at: point)),
            onNothingToOpen: { [weak self] in self?.giveBackToFinder(url) })
        bringForwardOnceFinderIsInFront()
    }

    private func frameForClick(at point: CGPoint) -> SessionFrame? {
        guard let primary = NSScreen.screens.first else { return nil }
        let place = NSPoint(x: point.x, y: primary.frame.height - point.y)
        let screen = NSScreen.screens.first { NSMouseInRect(place, $0.frame, false) } ?? primary
        let source = AppServices.shared.windows.focused
        let window = source?.window
        let frame = window?.styleMask.contains(.fullScreen) == true ? source?.frameBeforeFullScreen : window?.frame
        return WindowPlacement.forDesktopClick(
            source: frame.map { SessionFrame($0) }, clicked: SessionFrame(screen.visibleFrame),
            preferred: (Double(Metrics.windowSize.width), Double(Metrics.windowSize.height)),
            minSize: (Double(Metrics.windowMinSize.width), Double(Metrics.windowMinSize.height)))
    }

    /// We cannot open it (no access, gone): Finder gets the folder after all, and that window is not taken.
    private func giveBackToFinder(_ url: URL) {
        Self.trace("could not open \(url.path) here: Finder opens it")
        leftInFinder += 1
        expectFinderWindows(opening: [url])
        guard !AppServices.shared.environment.isE2E,
            let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: SystemFinderBridge.finderBundleID)
        else { return }
        NSWorkspace.shared.open([url], withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Super Explorer comes to the front. The activation is granted from Finder only, so it is asked for once Finder is in front (a quick
    /// double-click can be over before its first click has brought Finder forward) and the mouse button is up again (the click Finder
    /// gets on the icon would take the front back). Looked at again a few times: asked once more if Finder still is in front, left
    /// alone as soon as the user is somewhere else.
    private func bringForwardOnceFinderIsInFront() {
        if AppServices.shared.environment.isE2E {
            activations += 1
            return
        }
        Task {
            let ours = ProcessInfo.processInfo.processIdentifier
            var asked = 0, sawFinder = false
            for _ in 0..<60 {   // 1.2 s
                try? await Task.sleep(for: .milliseconds(20))
                let front = NSWorkspace.shared.frontmostApplication
                if front?.processIdentifier == ours {
                    if asked > 0 { return }
                    continue   // we were in front already? then Finder's click may still take it: keep looking
                }
                guard front?.bundleIdentifier == SystemFinderBridge.finderBundleID else {
                    if sawFinder { return }   // the user went elsewhere
                    continue
                }
                sawFinder = true
                guard !CGEventSource.buttonState(.combinedSessionState, button: .left), asked < 4 else { continue }
                if FocusHandOver.bringForward(finder: front) {
                    asked += 1
                    if asked == 1 { activations += 1 }
                    Self.trace("asked to come forward (\(asked))")
                }
                try? await Task.sleep(for: .milliseconds(140))
            }
        }
    }
}
