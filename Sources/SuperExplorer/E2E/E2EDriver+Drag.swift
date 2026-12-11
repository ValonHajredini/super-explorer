import AppKit

extension E2EDriver {
    /// `drag`: `{from: {x, y} | {identifier} | fromIdentifier, to: {x, y} | {identifier} | toIdentifier [, modifiers, steps, escape, capture, window]}` — a real left-button
    /// drag: a mouse-down at `from`, `steps` dragged events along the straight line, a mouse-up at `to`. Points are window
    /// coordinates (origin top-left, points), the same space `click {x, y}` and `elements` frames use; an identifier means the
    /// centre of that element. Everything is queued first and the app's own event tracking loops (a column divider, a
    /// selection rectangle, a table's drag) consume it in order, exactly as they do a real drag. `escape: true` presses Esc just
    /// before the release (a tracking loop that honours Esc cancels). `capture: <png path>` saves a screenshot of the window while
    /// the button is still down at `to` (a selection rectangle, a divider mid-drag) — the only moment such a picture exists.
    func drag(_ p: [String: Any]) async throws -> Any {
        let controller = try controller(p)
        guard let window = controller.window else { throw DriverError("no window") }
        let start = try dragPoint(p, "from", window: window)
        let end = try dragPoint(p, "to", window: window)
        let flags = Self.modifierFlags(p["modifiers"] as? [String] ?? [])
        let steps = max(1, (p["steps"] as? Int) ?? 8)
        // a drag starts a fresh click sequence: wait out the double-click interval after an earlier click or drag
        await settle(Int(NSEvent.doubleClickInterval * 1000) / 4)
        if let last = Self.lastClick {
            let remaining = last.at + NSEvent.doubleClickInterval + 0.05 - ProcessInfo.processInfo.systemUptime
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        }

        func post(_ type: NSEvent.EventType, _ point: NSPoint, pressure: Float) {
            Self.dragEventNumber += 1
            guard
                let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: Self.dragEventNumber, clickCount: 1,
                    pressure: pressure)
            else { return }
            NSApp.postEvent(event, atStart: false)
        }
        var captured: [String: Any]?
        post(.leftMouseDown, start, pressure: 1)
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            post(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t), pressure: 1)
        }
        if let capture = p["capture"] as? String {
            // let the tracking loop take the press and every dragged event, then picture what it drew; the release comes after
            await settle(150)
            var shot = p
            shot["path"] = capture
            captured = (try? await screenshot(shot)) as? [String: Any]
        }
        if (p["escape"] as? Bool) == true, let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false, keyCode: 53)
        {
            NSApp.postEvent(escape, atStart: false)  // Esc while the button is down
        }
        post(.leftMouseUp, end, pressure: 0)
        await settle(150)
        Self.lastClick = (end, ProcessInfo.processInfo.systemUptime)
        var answer: [String: Any] = ["from": ["x": start.x, "y": window.frame.height - start.y], "to": ["x": end.x, "y": window.frame.height - end.y]]
        if let captured { answer["capture"] = captured }  // what `screenshot` answers: `method`, and a `note` on a fallback
        return answer
    }

    private static var dragEventNumber = 500_000

    /// A drag end in window base coordinates (origin bottom-left): `{x, y}` under `key`, or the centre of `<key>Identifier`.
    private func dragPoint(_ p: [String: Any], _ key: String, window: NSWindow) throws -> NSPoint {
        if let point = p[key] as? [String: Any], let x = (point["x"] as? NSNumber)?.doubleValue,
            let y = (point["y"] as? NSNumber)?.doubleValue
        {
            return NSPoint(x: x, y: window.frame.height - y)
        }
        if let identifier = (p[key] as? [String: Any])?["identifier"] as? String ?? p["\(key)Identifier"] as? String {
            let found = try findElements(["identifier": identifier], window: window)
            guard let frame = found.first?.frame, frame.width > 0, frame.height > 0 else {
                throw DriverError("drag: no element with identifier \(identifier)")
            }
            return NSPoint(x: frame.midX, y: window.frame.height - frame.midY)
        }
        throw DriverError("drag needs '\(key)' {x, y} or '\(key)Identifier'")
    }
}
