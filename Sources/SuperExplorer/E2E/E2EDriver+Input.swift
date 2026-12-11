import AppKit
import Carbon.HIToolbox
import SuperExplorerCore

extension E2EDriver {
    private static var eventCounter = 100_000
    private static var lastClick: (point: NSPoint, at: TimeInterval)?

    // MARK: click

    /// `click`: `{identifier | label [, role] | x, y} [, index, count, modifiers, button, window]`.
    /// A real `NSEvent` mouse down/up pair at the element's centre goes through the app's event queue, so hit-testing,
    /// table selection and double-click actions all run for real.
    func click(_ p: [String: Any]) async throws -> Any {
        let controller = try controller(p)
        guard let window = controller.window else { throw DriverError("no window") }
        // like Playwright's actions, a click waits (up to `timeout` ms, default 3000) for its element to exist and have a frame
        let point = try await resolvePointWaiting(p, window: window)
        let count = max(1, (p["count"] as? Int) ?? 1)
        let right = (p["button"] as? String) == "right"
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
        for n in 1...count {
            post(mouse: right ? .rightMouseDown : .leftMouseDown, at: point, window: window, clickCount: n, flags: flags)
            post(mouse: right ? .rightMouseUp : .leftMouseUp, at: point, window: window, clickCount: n, flags: flags)
            await settle(n < count ? 25 : 80)
        }
        if collapsesLater { await settle(Int((NSEvent.doubleClickInterval + 0.1) * 1000)) }
        Self.lastClick = (point, ProcessInfo.processInfo.systemUptime)
        return ["x": point.x, "y": window.frame.height - point.y]
    }

    // MARK: drag

    /// `drag`: `{from: {x, y} | {identifier…}, to: {…}, modifiers?, steps?}` — a real press, `steps` pointer movements and the
    /// release. All of it is queued in one main-actor turn, so a tracking loop in the app (the list's selection rectangle, a
    /// column divider) consumes the events back to back, as it would from a fast hand.
    func drag(_ p: [String: Any]) async throws -> Any {
        let controller = try controller(p)
        guard let window = controller.window else { throw DriverError("no window") }
        guard let from = p["from"] as? [String: Any], let to = p["to"] as? [String: Any] else { throw DriverError("drag needs 'from' and 'to'") }
        let start = try resolvePoint(from, window: window)
        let end = try resolvePoint(to, window: window)
        let steps = max(2, (p["steps"] as? Int) ?? 8)
        let flags = Self.modifierFlags(p["modifiers"] as? [String] ?? [])
        // like a click: a press close to an earlier one inside the double-click interval would be read as a double-click
        if let last = Self.lastClick {
            let remaining = last.at + NSEvent.doubleClickInterval + 0.05 - ProcessInfo.processInfo.systemUptime
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        }
        post(mouse: .leftMouseDown, at: start, window: window, clickCount: 1, flags: flags)
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let point = NSPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            post(mouse: .leftMouseDragged, at: point, window: window, clickCount: 1, flags: flags)
        }
        if (p["escape"] as? Bool) == true, let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false, keyCode: UInt16(kVK_Escape))
        {
            NSApp.postEvent(escape, atStart: false)  // Esc while the button is down: a tracking loop cancels
        }
        post(mouse: .leftMouseUp, at: end, window: window, clickCount: 1, flags: flags)
        await settle(150)
        Self.lastClick = (end, ProcessInfo.processInfo.systemUptime)
        return ["from": ["x": start.x, "y": window.frame.height - start.y], "to": ["x": end.x, "y": window.frame.height - end.y]]
    }

    private func resolvePointWaiting(_ p: [String: Any], window: NSWindow) async throws -> NSPoint {
        let timeout = Double((p["timeout"] as? Int) ?? 3000) / 1000
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            do { return try resolvePoint(p, window: window) } catch {
                if ProcessInfo.processInfo.systemUptime > deadline { throw error }
                await settle(40)
            }
        }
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
        let controller = try controller(p)
        guard let window = controller.window else { throw DriverError("no window") }
        AppServices.shared.windows.markFocused(controller)
        let via = try sendKey(chord, window: window)
        await settle(80)
        return ["via": via]
    }

    /// `type`: `{text: "abc"}` typed into the window's first responder, one key event per character.
    func type(_ p: [String: Any]) async throws -> Any {
        guard let text = p["text"] as? String else { throw DriverError("type needs 'text'") }
        let controller = try controller(p)
        guard let window = controller.window else { throw DriverError("no window") }
        for ch in text {
            let shifted = ch.isUppercase || "~!@#$%^&*()_+{}|:\"<>?".contains(ch)
            _ = try sendKey(KeyChord(key: String(ch).lowercased(), modifiers: shifted ? [.shift] : []), window: window, typed: String(ch))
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

        if flags.contains(.command) || flags.contains(.control), let item = Self.menuItem(matching: down), let menu = item.menu {
            menu.update()
            if item.isEnabled || Self.responderValidates(item, window: window) {
                Self.perform(item, in: window)
            }
            return "menu"
        }
        if KeyRouter.handle(down, window: window) { return "router" }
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
        guard let path = p["path"] as? [String], !path.isEmpty else { throw DriverError("menu needs 'path'") }
        guard var menu = NSApp.mainMenu else { throw DriverError("no main menu") }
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
            guard let found = menu.items.first(where: { Self.matches($0.title, title) }) else {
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
            }
            performed = true
        }
        return [
            "found": true, "enabled": enabled, "performed": performed, "title": item.title,
            "key": item.keyEquivalent, "checked": item.state == .on,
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
