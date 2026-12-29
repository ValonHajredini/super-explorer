import AppKit
import Carbon.HIToolbox
import SuperExplorerCore

extension E2EDriver {
    private static var eventCounter = 100_000
    /// The last click or drag (a press close in time to it would be read as a double-click): `click` and `drag` both wait it out.
    static var lastClick: (point: NSPoint, at: TimeInterval)?

    // MARK: click

    /// `click`: `{identifier | label [, role] | x, y} [, index, count, modifiers, button, window | target]`.
    /// A real `NSEvent` mouse down/up pair at the element's centre goes through the app's event queue, so hit-testing,
    /// table selection and double-click actions all run for real.
    func click(_ p: [String: Any]) async throws -> Any {
        let window = try window(p)
        // like Playwright's actions, a click waits (up to `timeout` ms, default 3000) for its element to exist and have a frame
        let point = try await resolvePointWaiting(p, window: window)
        let count = max(1, (p["count"] as? Int) ?? 1)
        let right = (p["button"] as? String) == "right"
        // the mouse's extra buttons (back = 3, forward = 4): N1's navigation
        // … or any other extra button by its number (`buttonNumber`: what a mouse that numbers its side buttons 5 / 6 would send — MS1)
        if let extra = ["back": 3, "forward": 4][(p["button"] as? String) ?? ""] ?? (p["buttonNumber"] as? Int) {
            postExtraMouseButton(extra, at: point, window: window)
            await settle(80)
            return ["x": point.x, "y": window.frame.height - point.y]
        }
        let flags = Self.modifierFlags(p["modifiers"] as? [String] ?? [])
        // A plain click on a row that is part of a multi-selection collapses the selection only after the double-click
        // interval (AppKit waits to see whether a double-click is coming): wait that out so the click has taken effect.
        let collapsesLater = !right && count == 1 && flags.intersection([.command, .shift, .control]).isEmpty
            && Self.isInsideMultiSelection(window: window, point: point)
        // AppKit chains mouse-downs that follow each other within the system double-click interval into one click sequence:
        // - two clicks on the same spot are a double-click to a table, whatever their `clickCount` says (a test that clicks
        //   the same row twice in a row means two separate clicks);
        // - a double-click that starts within the interval of ANY earlier click is mis-chained and does not fire its action.
        // So a click waits the interval out after a click on the same spot, and a double-click after any earlier click
        // (a human is slower than the interval anyway).
        if let last = Self.lastClick {
            let sameSpot = abs(last.point.x - point.x) < 4 && abs(last.point.y - point.y) < 4
            if sameSpot || count >= 2 {
                let remaining = last.at + NSEvent.doubleClickInterval + 0.05 - ProcessInfo.processInfo.systemUptime
                if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
            }
        }
        // A real double-click is two clicks a human apart: each down/up pair is processed completely before the next is
        // posted (queueing all four at once makes NSTableView peek ahead, see the second down, fire its double-action
        // at once and skip selecting the row). The pair's mouse-up is posted right behind its mouse-down, because a table's
        // mouseDown tracks until the up arrives. `clickCount` is what marks the second pair as the double-click.
        // a sheet is a window of its own: a click inside it goes to IT, in its own coordinates
        let (target, spot) = Self.route(point, from: window)
        // `hold` (ms): keep the button down that long before releasing it — a press-and-hold (Back's history menu)
        let hold = (p["hold"] as? Int) ?? 0
        for n in 1...count {
            post(mouse: right ? .rightMouseDown : .leftMouseDown, at: spot, window: target, clickCount: n, flags: flags)
            if hold > 0 { await settle(hold) }
            post(mouse: right ? .rightMouseUp : .leftMouseUp, at: spot, window: target, clickCount: n, flags: flags)
            await settle(n < count ? 25 : 80)
        }
        if collapsesLater { await settle(Int((NSEvent.doubleClickInterval + 0.1) * 1000)) }
        Self.lastClick = (point, ProcessInfo.processInfo.systemUptime)
        return ["x": point.x, "y": window.frame.height - point.y]
    }

    /// Where a click at `point` (window base coordinates of `window`) lands: inside an attached sheet, or a panel floating over the
    /// window (the path bar's suggestions), it is THAT window's event, at its own coordinates (their elements are reported in the
    /// parent window's coordinates, see `collectElements`).
    static func route(_ point: NSPoint, from window: NSWindow) -> (window: NSWindow, point: NSPoint) {
        let screen = window.convertPoint(toScreen: point)
        for other in overlayWindows(of: window) where other.frame.contains(screen) {
            return (other, other.convertPoint(fromScreen: screen))
        }
        return (window, point)
    }

    /// The mouse's extra buttons as the system delivers them: `otherMouseDown` / `otherMouseUp` with a button number (3 = back,
    /// 4 = forward). Built from CGEvents, because `NSEvent.mouseEvent` cannot carry a button number.
    private func postExtraMouseButton(_ button: Int, at point: NSPoint, window: NSWindow) {
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        for type in [CGEventType.otherMouseDown, .otherMouseUp] {
            guard let button32 = UInt32(exactly: button), let cgButton = CGMouseButton(rawValue: button32),
                let cg = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: cgButton)
            else { continue }
            cg.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            if let event = NSEvent(cgEvent: cg) { NSApp.postEvent(event, atStart: false) }
        }
    }

    /// `swipe`: `{direction: left | right | up | down} + {identifier | label [, role] | x, y} [, window]` — the navigation-swipe
    /// gesture as the system delivers it (`NSEvent.EventType.swipe`), over that element or point: what a three-finger trackpad
    /// swipe makes, and what a mouse driver (Logi Options+, Mac Mouse Fix, LinearMouse) posts for a mouse's Back / Forward
    /// buttons — "left" (`deltaX` +1) is Back, "right" Forward. Two events, exactly as Logi Options+ posts them (MS1): the
    /// gesture beginning with no direction, then its end with the direction. Built from CGEvents, the only way to make one.
    func swipe(_ p: [String: Any]) async throws -> Any {
        let window = try window(p)
        let point = try await resolvePointWaiting(p, window: window)
        // IOHIDSwipeMask (IOHIDEventTypes.h)
        guard let mask = ["up": 1, "down": 2, "left": 4, "right": 8][(p["direction"] as? String) ?? ""] else {
            throw DriverError("swipe needs 'direction': left, right, up or down")
        }
        let screen = window.convertPoint(toScreen: point)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let location = CGPoint(x: screen.x, y: primaryHeight - screen.y)
        var posted: [[String: Any]] = []
        // (kIOHIDEventPhaseBegan = 1, no direction) then (kIOHIDEventPhaseEnded = 4, the direction)
        for (phase, swipeMask) in [(1, 0), (4, mask)] {
            guard let cg = CGEvent(source: nil), let type = CGEventField(rawValue: 55), let subtype = CGEventField(rawValue: 110),
                let direction = CGEventField(rawValue: 115), let phaseField = CGEventField(rawValue: 132)
            else { continue }
            cg.setIntegerValueField(type, value: 29)  // NSEventTypeGesture
            cg.setIntegerValueField(subtype, value: 16)  // kIOHIDEventTypeNavigationSwipe
            cg.setIntegerValueField(direction, value: Int64(swipeMask))
            cg.setIntegerValueField(phaseField, value: Int64(phase))
            cg.location = location
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            guard let event = NSEvent(cgEvent: cg) else { continue }
            posted.append([
                "type": Int(event.type.rawValue), "isSwipe": event.type == .swipe, "deltaX": event.type == .swipe ? Double(event.deltaX) : 0,
                "hasWindow": event.window != nil, "windowNumber": event.windowNumber, "x": event.locationInWindow.x, "y": event.locationInWindow.y,
            ])
            NSApp.postEvent(event, atStart: false)
        }
        await settle(80)
        return ["x": point.x, "y": window.frame.height - point.y, "posted": posted]
    }

    // MARK: drag

    func resolvePointWaiting(_ p: [String: Any], window: NSWindow) async throws -> NSPoint {
        let timeout = Double((p["timeout"] as? Int) ?? 3000) / 1000
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            do {
                let point = try resolvePoint(p, window: window)
                // a named element whose place is still empty toolbar is not there to be pressed yet: wait, and after the
                // timeout press anyway
                if p["x"] != nil || !Self.isOnBareToolbar(point, window: window) || ProcessInfo.processInfo.systemUptime > deadline {
                    return point
                }
            } catch {
                if ProcessInfo.processInfo.systemUptime > deadline { throw error }
            }
            await settle(40)
        }
    }

    /// Right after launch a toolbar item is reported at its place a moment before its glass capsule can take the mouse: a press
    /// there lands on the toolbar itself and is lost (seen with the layout switch beside the view switch, SP1).
    private static func isOnBareToolbar(_ point: NSPoint, window: NSWindow) -> Bool {
        guard let hit = window.contentView?.superview?.hitTest(point) else { return false }
        return String(describing: Swift.type(of: hit)) == "NSToolbarView"
    }

    /// Is `point` (window base coordinates) on a selected row of a table that has several rows selected?
    private static func isInsideMultiSelection(window: NSWindow, point: NSPoint) -> Bool {
        var view = window.contentView?.superview?.hitTest(point)
        while let v = view, !(v is NSTableView) { view = v.superview }
        guard let table = view as? NSTableView, table.selectedRowIndexes.count > 1 else { return false }
        let row = table.row(at: table.convert(point, from: nil))
        return row >= 0 && table.selectedRowIndexes.contains(row)
    }

    /// Window coordinates (bottom-left origin, what `NSEvent.locationInWindow` wants) of where to click.
    private func resolvePoint(_ p: [String: Any], window: NSWindow) throws -> NSPoint {
        if let x = (p["x"] as? NSNumber)?.doubleValue, let y = (p["y"] as? NSNumber)?.doubleValue {
            return NSPoint(x: x, y: window.frame.height - y)
        }
        let matches = try findElements(p, window: window)
        let index = (p["index"] as? Int) ?? 0
        guard index < matches.count else { throw DriverError("no element matches \(Self.describe(p)) (index \(index), \(matches.count) found)") }
        let frame = matches[index].frame
        guard frame.width > 0, frame.height > 0 else { throw DriverError("element \(Self.describe(p)) has no frame (not on screen)") }
        return NSPoint(x: frame.midX, y: window.frame.height - frame.midY)
    }

    func findElements(_ p: [String: Any], window: NSWindow) throws -> [E2EElement] {
        let id = p["identifier"] as? String
        let label = p["label"] as? String
        let role = p["role"] as? String
        guard id != nil || label != nil else { throw DriverError("click needs identifier, label or x/y") }
        return try collectElements(window: window).filter { e in
            if let id, e.identifier != id { return false }
            if let label, e.label != label { return false }
            if let role, e.role != role { return false }
            return true
        }
    }

    static func describe(_ p: [String: Any]) -> String {
        ["identifier", "label", "role"].compactMap { k in (p[k] as? String).map { "\(k)=\($0)" } }.joined(separator: " ")
    }

    private func post(mouse type: NSEvent.EventType, at point: NSPoint, window: NSWindow, clickCount: Int, flags: NSEvent.ModifierFlags) {
        let pressed = type == .leftMouseDown || type == .rightMouseDown || type == .leftMouseDragged
        // real events carry an increasing event number; a table ignores a repeat of the number it last handled
        Self.eventCounter += 1
        guard
            let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: Self.eventCounter, clickCount: clickCount,
                pressure: pressed ? 1 : 0)
        else { return }
        // through the app's queue (not `window.sendEvent`): a table's mouseDown tracks until the mouse-up, which must
        // already be queued behind it
        NSApp.postEvent(event, atStart: false)
    }

    // MARK: keys

    /// `key`: `{key: "cmd+down" | "return" | "a" [, window]}`. Order: the menu bar's key equivalents, then the key router
    /// (shortcuts that are not in a menu), then the window's responder chain — what a real keystroke goes through.
    func key(_ p: [String: Any]) async throws -> Any {
        guard let spec = p["key"] as? String else { throw DriverError("key needs 'key'") }
        guard let chord = KeyChord(spec) else { throw DriverError("cannot parse key '\(spec)'") }
        let window = try window(p)
        // a sheet (`"sheet": true`) is keyed for the browser window it belongs to
        if p["windowNumber"] == nil, let controller = (window.sheetParent ?? window).windowController as? BrowserWindowController {
            AppServices.shared.windows.markFocused(controller)
        }
        let via = try sendKey(chord, window: window.attachedSheet ?? window)
        await settle(80)
        return ["via": via]
    }

    /// `type`: `{text: "abc"}` typed into the window's first responder, one key event per character.
    func type(_ p: [String: Any]) async throws -> Any {
        guard let text = p["text"] as? String else { throw DriverError("type needs 'text'") }
        let window = try window(p)
        for ch in text {
            let shifted = ch.isUppercase || "~!@#$%^&*()_+{}|:\"<>?".contains(ch)
            _ = try sendKey(KeyChord(key: String(ch).lowercased(), modifiers: shifted ? [.shift] : []), window: window.attachedSheet ?? window, typed: String(ch))
            await settle(8)
        }
        await settle(60)
        return ["typed": text.count]
    }

    private func sendKey(_ chord: KeyChord, window: NSWindow, typed: String? = nil) throws -> String {
        let isFunctionKey = chord.key.unicodeScalars.first.map { (0xF700...0xF8FF).contains($0.value) } ?? false
        var flags = chord.modifiers
        if isFunctionKey { flags.formUnion([.numericPad, .function]) }
        // a real keystroke with Shift held reports the SHIFTED character even in `charactersIgnoringModifiers` ("H" for ⇧⌘H);
        // menu matching relies on it (a lowercase "h" would also match ⌘H)
        let isLetter = chord.key.count == 1 && chord.key.first!.isLetter
        let ignoringModifiers = (flags.contains(.shift) && isLetter) ? chord.key.uppercased() : chord.key
        let characters = typed ?? ignoringModifiers
        guard
            let down = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: ignoringModifiers,
                isARepeat: false, keyCode: Self.keyCode(for: chord.key)),
            let up = NSEvent.keyEvent(
                with: .keyUp, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: ignoringModifiers,
                isARepeat: false, keyCode: Self.keyCode(for: chord.key))
        else { throw DriverError("cannot build a key event for '\(chord.key)'") }

        // AppKit offers a ⌘-key to the key window before the menu bar: an auxiliary window (Get Info) closes itself on ⌘W that way,
        // while the Close Window line acts on the browser window behind it
        if flags.contains(.command), Tabs.isCloseableAuxiliary(window), window.performKeyEquivalent(with: down) { return "window" }
        // ⌥ alone counts too (the launcher's ⌥1…⌥9 are menu key equivalents) — but only when no text field has the keyboard. That is
        // what AppKit does (measured): a key with ⌥ and neither ⌘ nor ⌃ goes to the first responder FIRST and reaches the menu bar only
        // when nothing in the responder chain takes it, so a text field types it (⌥5 is "[" on a German keyboard) and no menu line —
        // enabled or not — ever sees it.
        let optionOnly = flags.contains(.option) && !flags.contains(.command) && !flags.contains(.control)
        let menuFirst = flags.contains(.command) || flags.contains(.control) || (optionOnly && !(window.firstResponder is NSText || window.firstResponder is RawKeyResponder))
        // the real app's order (`SuperExplorerApplication.sendEvent`): the key router sees a key down BEFORE AppKit offers it to the menu
        // bar — a chord a command lists in `extraKeys` (⌃Tab, ⇧⌘W, the ⌘R that Show Original and Show in Enclosing Folder share) is the
        // router's, whatever menu line also carries it
        if NSApp.modalWindow == nil, KeyRouter.handle(down, window: window) { return "router" }
        if menuFirst, let item = Self.menuItem(matching: down), let menu = item.menu {
            menu.update()
            if item.isEnabled || Self.responderValidates(item, window: window) {
                Self.perform(item, in: window)
            }
            return "menu"
        }
        window.sendEvent(down)
        window.sendEvent(up)
        return "responder"
    }

    static func modifierFlags(_ names: [String]) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for name in names {
            switch name.lowercased() {
            case "cmd", "command": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "opt", "alt", "option": flags.insert(.option)
            case "ctrl", "control": flags.insert(.control)
            default: break
            }
        }
        return flags
    }

    /// US-layout virtual key codes (what a real keyboard event carries).
    static func keyCode(for key: String) -> UInt16 {
        let table: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
            "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
            "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
            "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, ".": kVK_ANSI_Period, ",": kVK_ANSI_Comma,
            "/": kVK_ANSI_Slash, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, ";": kVK_ANSI_Semicolon,
            "'": kVK_ANSI_Quote, "`": kVK_ANSI_Grave, "\\": kVK_ANSI_Backslash, " ": kVK_Space, "\r": kVK_Return,
            "\t": kVK_Tab, "\u{1B}": kVK_Escape, "\u{8}": kVK_Delete,
            String(UnicodeScalar(NSUpArrowFunctionKey)!): kVK_UpArrow, String(UnicodeScalar(NSDownArrowFunctionKey)!): kVK_DownArrow,
            String(UnicodeScalar(NSLeftArrowFunctionKey)!): kVK_LeftArrow, String(UnicodeScalar(NSRightArrowFunctionKey)!): kVK_RightArrow,
            String(UnicodeScalar(NSDeleteFunctionKey)!): kVK_ForwardDelete, String(UnicodeScalar(NSHomeFunctionKey)!): kVK_Home,
            String(UnicodeScalar(NSEndFunctionKey)!): kVK_End, String(UnicodeScalar(NSPageUpFunctionKey)!): kVK_PageUp,
            String(UnicodeScalar(NSPageDownFunctionKey)!): kVK_PageDown,
        ]
        return UInt16(table[key] ?? 0)
    }

    // MARK: menu and commands

    /// `menu`: `{path: ["Go", "Enclosing Folder"], perform: true}` — finds the real `NSMenuItem`, validates it and
    /// (unless `perform` is false) performs it. Answers `{found, enabled, performed, title, key}`.
    func menu(_ p: [String: Any]) throws -> Any {
        guard var path = p["path"] as? [String], !path.isEmpty else { throw DriverError("menu needs 'path'") }
        var menu: NSMenu
        if path.first == "Context Menu" {
            // the right-click menu the last right-click built (an e2e app does not show it: a popup is modal) — C1
            guard let popup = ContextMenuBuilder.lastPopup else { throw DriverError("no context menu was built yet: right-click first") }
            path.removeFirst()
            guard !path.isEmpty else { throw DriverError("menu path needs an item after 'Context Menu'") }
            menu = popup
        } else {
            guard let main = NSApp.mainMenu else { throw DriverError("no main menu") }
            menu = main
        }
        var item: NSMenuItem?
        // with no window open (every window was closed) the menu still works: File ▸ New Window has a target of its own
        let targetWindow = try? window(p)
        for (depth, title) in path.enumerated() {
            menu.update()
            // items with no target are validated by the responder chain of the key window, which an e2e app does not have:
            // do it for the focused window, so titles that follow state ("Hide Sidebar" / "Show Sidebar") are current
            if let targetWindow {
                for candidate in menu.items where candidate.target == nil { _ = Self.responderValidates(candidate, window: targetWindow) }
            }
            // an exact title first: "Send with Super Drop" (a submenu) and "Send with Super Drop…" (a command) differ only by the ellipsis (NB11)
            guard let found = menu.items.first(where: { $0.title == title }) ?? menu.items.first(where: { Self.matches($0.title, title) }) else {
                let titles = menu.items.map(\.title).filter { !$0.isEmpty }
                throw DriverError("menu item '\(title)' not found in \(menu.title) (has \(titles))")
            }
            item = found
            if depth < path.count - 1 {
                guard let sub = found.submenu else { throw DriverError("'\(title)' has no submenu") }
                menu = sub
            }
        }
        guard let item else { throw DriverError("empty menu path") }
        menu.update()  // runs validation: `enabled` is what the user would see
        let window = targetWindow
        let enabled = item.isEnabled || window.map { Self.responderValidates(item, window: $0) } ?? false
        var performed = false
        if (p["perform"] as? Bool ?? true), enabled {
            if let window {
                Self.perform(item, in: window)
            } else if let action = item.action, let target = item.target {
                NSApp.sendAction(action, to: target, from: item)
            } else if item.action == #selector(NSApplication.terminate(_:)) {
                // Quit with no browser window on screen (TM9: every window put away): as `perform` does it, from the run loop
                NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
            }
            performed = true
        }
        return [
            "found": true, "enabled": enabled, "performed": performed, "title": item.title,
            "key": item.keyEquivalent, "checked": item.state == .on, "hidden": item.isHidden,
        ]
    }

    /// The main-menu item whose key equivalent and modifiers match a key event (searching submenus).
    static func menuItem(matching event: NSEvent) -> NSMenuItem? {
        guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else { return nil }
        let mods = event.modifierFlags.intersection(KeyChord.relevantModifiers)
        func search(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if let sub = item.submenu, let hit = search(sub) { return hit }
                if !item.keyEquivalent.isEmpty, item.keyEquivalent.lowercased() == chars,
                    item.keyEquivalentModifierMask.intersection(KeyChord.relevantModifiers) == mods
                {
                    return item
                }
            }
            return nil
        }
        return NSApp.mainMenu.flatMap(search)
    }

    /// An e2e app has no key window, so AppKit finds no target for a menu item that names none (Select All, Copy…) and
    /// dims it. These two do what AppKit does for the key window: walk the focused window's responder chain.
    static func responderValidates(_ item: NSMenuItem, window: NSWindow) -> Bool {
        guard item.target == nil, let action = item.action else { return false }
        var responder: NSResponder? = window.firstResponder
        while let r = responder {
            if r.responds(to: action) {
                if let validating = r as? NSMenuItemValidation { return validating.validateMenuItem(item) }
                if let validating = r as? NSUserInterfaceValidations { return validating.validateUserInterfaceItem(item) }
                return true
            }
            responder = r.nextResponder
        }
        if window.responds(to: action) { return true }
        if let controller = window.windowController, controller.responds(to: action) {
            // the window controller answers the Edit actions for the file panes and says itself whether one applies
            if let validating = controller as? NSMenuItemValidation { return validating.validateMenuItem(item) }
            return true
        }
        return false
    }

    static func perform(_ item: NSMenuItem, in window: NSWindow) {
        guard let action = item.action else { return }
        if let target = item.target {
            NSApp.sendAction(action, to: target, from: item)
        } else if action == #selector(NSApplication.terminate(_:)) {
            // Quit (TM2 asks about a busy terminal): the application is in no window's responder chain. From the run loop, as `quit` does.
            NSApp.perform(action, with: nil, afterDelay: 0)
        } else if let first = window.firstResponder, first.tryToPerform(action, with: item) {
            return
        } else if window.tryToPerform(action, with: item) {
            return
        } else if let controller = window.windowController {
            _ = controller.tryToPerform(action, with: item)
        }
    }

    private static func matches(_ title: String, _ wanted: String) -> Bool {
        func norm(_ s: String) -> String { s.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").lowercased() }
        return norm(title) == norm(wanted)
    }

    /// `toolbarMenu`: `{item: "go.back" [, index: 1] [, window]}` — the menu behind a toolbar item (an `NSMenuToolbarItem`: the Back /
    /// Forward history that opens when the button is held down). A native menu cannot be driven by clicks (tracking is modal),
    /// so this asks the item for its menu exactly as AppKit does when it opens (`menuNeedsUpdate`), answers the lines, and
    /// with `index` chooses that line as a click on it would.
    func toolbarMenu(_ p: [String: Any]) throws -> Any {
        guard let id = p["item"] as? String else { throw DriverError("toolbarMenu needs 'item'") }
        guard let toolbar = try window(p).toolbar else { throw DriverError("the window has no toolbar") }
        func find(_ items: [NSToolbarItem]) -> NSMenuToolbarItem? {
            for item in items {
                if let menuItem = item as? NSMenuToolbarItem, menuItem.itemIdentifier.rawValue == id { return menuItem }
                if let group = item as? NSToolbarItemGroup, let found = find(group.subitems) { return found }
            }
            return nil
        }
        guard let item = find(toolbar.items) else { throw DriverError("no menu toolbar item '\(id)'") }
        let menu = item.menu
        menu.delegate?.menuNeedsUpdate?(menu)
        // the lines the open menu SHOWS: a hidden item is no line (AppKit hides the first item of a pull-down's menu when it is
        // replaced — "as Icons" was in the menu and not on screen); `index` counts the shown lines, like the titles
        let shown = menu.items.filter { !$0.isHidden }
        let titles = shown.map(\.title)
        var performed = false
        if let index = p["index"] as? Int, shown.indices.contains(index) {
            menu.performActionForItem(at: menu.index(of: shown[index]))
            performed = true
        }
        return ["titles": titles, "performed": performed, "hidden": menu.items.filter(\.isHidden).map(\.title)]
    }

    /// `contextMenu`: `{identifier | label | x, y [, index] [, pick] [, window]}` — the context menu a right-click at that element
    /// (or point) would open. A native context menu is modal, so it is never popped up: the view under the point is asked for
    /// `menu(for:)` with a real right-mouse-down event, exactly as AppKit does, and the lines are answered. With `pick`, that
    /// line is chosen as a click on it would.
    func contextMenu(_ p: [String: Any]) throws -> Any {
        let controller = try controller(p)
        guard let window = controller.window else { throw DriverError("no window") }
        let point = try resolvePoint(p, window: window)
        let (target, spot) = Self.route(point, from: window)
        Self.eventCounter += 1
        guard
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: spot, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: target.windowNumber, context: nil, eventNumber: Self.eventCounter, clickCount: 1, pressure: 1),
            let frameView = target.contentView?.superview
        else { throw DriverError("cannot build a right-click event") }
        var view = frameView.hitTest(spot)
        var menu: NSMenu?
        while let v = view, menu == nil {
            menu = v.menu(for: event)
            view = v.superview
        }
        guard let menu else { return ["titles": [String](), "performed": false, "hasMenu": false] }
        menu.delegate?.menuNeedsUpdate?(menu)
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        var performed = false
        if let pick = p["pick"] as? Int, menu.items.indices.contains(pick) {
            menu.performActionForItem(at: pick)
            performed = true
        }
        return ["titles": titles, "performed": performed, "hasMenu": true]
    }

    /// `command`: `{id: "go.back"}` — runs a registered command if it is enabled.
    func command(_ p: [String: Any]) throws -> Any {
        guard let id = p["id"] as? String else { throw DriverError("command needs 'id'") }
        guard let command = AppRegistry.shared.command(id) else { throw DriverError("no command '\(id)'") }
        guard let controller = try? controller(p) else {
            // no window open: only a command that says it can run without one (File ▸ New Window)
            guard let runWithoutWindow = command.runWithoutWindow else { throw DriverError("no window is open") }
            runWithoutWindow()
            return ["enabled": true, "performed": true]
        }
        let ctx = controller.context.commandContext()
        let enabled = CommandDispatcher.shared.isEnabled(command, in: ctx)
        if enabled { command.run(ctx) }
        return ["enabled": enabled, "performed": enabled]
    }
}
