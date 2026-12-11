import AppKit

extension E2EDriver {
    /// `screenshot`: `{path, method?: "compositor" | "in-process", scale?: 2, target?: "<auxiliary window>"}` — the whole window as the user sees it (title bar,
    /// toolbar, sidebar, list, status bar).
    ///
    /// - `compositor` (default): the window as the system compositor draws it, via `screencapture -l <window number>` — the only way
    ///   to get Liquid Glass, vibrancy and the real toolbar, because glass cannot be rendered into an off-screen bitmap. The picture
    ///   has the display's own scale (`scale` is ignored). An app may always capture its own windows; if the capture fails for any
    ///   reason (no display, no permission) the driver falls back to the in-process render and says so.
    /// - `in-process`: AppKit renders the window into a bitmap (`scale` x). No glass: vibrancy views are switched to their solid
    ///   inactive fill for the shot and put back. The answer carries `method` so a test can tell which one it got.
    func screenshot(_ p: [String: Any]) async throws -> Any {
        guard let path = p["path"] as? String else { throw DriverError("screenshot needs 'path'") }
        let window = try window(p)
        let wanted = (p["method"] as? String) ?? "compositor"
        window.displayIfNeeded()
        var failure = ""
        if wanted != "in-process" {
            // a loaded machine can be slow to put a fresh window on screen (WindowServer answers "could not create image from
            // window" until it has): keep the window in front without activating the app, and try for ~12 s before giving up
            for attempt in 1...8 {
                window.orderFrontRegardless()
                window.displayIfNeeded()
                await settle(attempt == 1 ? 200 : 1500)
                switch compositorCapture(of: window, to: path) {
                case .success(var captured):
                    // a sheet is a window of its own, which the capture of its parent leaves out: draw it in (`E2EDriver+SheetCapture`)
                    if await compositeSheet(of: window, into: path) { captured["sheet"] = true }
                    return captured
                case .failure(let reason): failure = "attempt \(attempt): \(reason)"
                }
            }
        }
        var result = try inProcessScreenshot(
            window: window, path: path, scale: max(1, min(3, (p["scale"] as? Int) ?? 2)), contentOnly: p["target"] != nil)
        result["method"] = "in-process"
        if wanted != "in-process" { result["note"] = "the compositor capture failed (\(failure)); this picture has no glass / vibrancy" }
        return result
    }

    private struct CaptureFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    /// `screencapture -x -o -l<window number>`: one window, no shadow, no sound.
    private func compositorCapture(of window: NSWindow, to path: String) -> Result<[String: Any], CaptureFailure> {
        guard window.windowNumber > 0 else { return .failure(CaptureFailure("the window has no window number")) }
        guard window.isVisible else { return .failure(CaptureFailure("the window is not on screen")) }
        let occlusion = window.occlusionState.contains(.visible) ? "visible" : "not visible (another Space? screen asleep or locked?)"
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(window.windowNumber)", path]
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        do { try process.run() } catch { return .failure(CaptureFailure("cannot start screencapture: \(error)")) }
        process.waitUntilExit()
        let stderr = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard process.terminationStatus == 0 else {
            return .failure(CaptureFailure("screencapture exited \(process.terminationStatus) \(stderr); window is \(occlusion)"))
        }
        guard let data = try? Data(contentsOf: url), data.count > 2_000, let rep = NSBitmapImageRep(data: data), rep.pixelsWide > 100, rep.pixelsHigh > 100
        else { return .failure(CaptureFailure("screencapture wrote no usable picture \(stderr)")) }
        return .success(["path": path, "width": rep.pixelsWide, "height": rep.pixelsHigh, "method": "compositor"])
    }

    /// `contentOnly`: draw the window's content view on the window background colour, not the whole frame view — for an auxiliary window
    /// such as a popover, whose frame is a blur material that cannot be drawn into a bitmap (it comes out as garbage).
    private func inProcessScreenshot(window: NSWindow, path: String, scale: Int, contentOnly: Bool = false) throws -> [String: Any] {
        guard let frameView = contentOnly ? window.contentView : window.contentView?.superview else { throw DriverError("window has no content") }

        var vibrancy: [(NSVisualEffectView, NSVisualEffectView.State)] = []
        func collect(_ view: NSView) {
            if let v = view as? NSVisualEffectView { vibrancy.append((v, v.state)) }
            view.subviews.forEach(collect)
        }
        collect(frameView)
        for (v, _) in vibrancy { v.state = .inactive }
        defer { for (v, state) in vibrancy { v.state = state } }

        window.displayIfNeeded()
        let bounds = frameView.bounds
        let pixelsWide = Int(bounds.width) * scale
        let pixelsHigh = Int(bounds.height) * scale
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep)
        else { throw DriverError("cannot allocate a bitmap") }
        rep.size = bounds.size  // points; the pixel size is what carries the scale
        // a fresh bitmap holds whatever was in that memory: clear it, or the transparent corners of a popover show garbage
        context.cgContext.clear(CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
        context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            if contentOnly {
                context.cgContext.setFillColor(NSColor.windowBackgroundColor.cgColor)
                context.cgContext.fill(CGRect(origin: .zero, size: bounds.size))
            }
            frameView.displayIgnoringOpacity(bounds, in: context)
        }
        // an attached sheet is a window of its own: draw it on top, where it sits (macOS 26 centres a sheet in its window)
        if let sheet = window.attachedSheet, let sheetView = sheet.contentView?.superview {
            sheet.displayIfNeeded()
            let at = NSPoint(x: sheet.frame.minX - window.frame.minX, y: sheet.frame.minY - window.frame.minY)
            context.cgContext.saveGState()
            context.cgContext.translateBy(x: at.x, y: at.y)  // points: the context is already scaled
            let sheetContext = NSGraphicsContext(cgContext: context.cgContext, flipped: false)
            sheet.effectiveAppearance.performAsCurrentDrawingAppearance {
                sheetView.displayIgnoringOpacity(sheetView.bounds, in: sheetContext)
            }
            context.cgContext.restoreGState()
        }
        guard let png = rep.representation(using: .png, properties: [:]) else { throw DriverError("cannot encode PNG") }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: url)
        return ["path": path, "width": pixelsWide, "height": pixelsHigh]
    }
}
