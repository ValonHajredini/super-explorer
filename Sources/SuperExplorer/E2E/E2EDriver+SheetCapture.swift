import AppKit

extension E2EDriver {
    /// A sheet (an `NSAlert`, a panel) is a window of its own: the compositor capture of its parent (`screencapture -l`) shows the
    /// parent dimmed and **no sheet** — a picture of nothing, when the sheet is what the screenshot is about. So when the window has
    /// a sheet, capture the sheet the same way (its own window, by number — never the screen) and draw it onto the parent's picture
    /// where it sits. Best effort: `false` leaves the picture as it was.
    @discardableResult
    func compositeSheet(of window: NSWindow, into path: String) async -> Bool {
        guard let sheet = window.attachedSheet, sheet.isVisible, sheet.windowNumber > 0 else { return false }
        await settle(400)  // the sheet fades in
        guard window.attachedSheet === sheet, sheet.isVisible else { return false }
        let sheetPath = path + ".sheet.png"
        defer { try? FileManager.default.removeItem(atPath: sheetPath) }
        // a capture that fails or hangs (ended at its deadline, `WindowCapture`) leaves the parent's picture as it was
        guard case .success = WindowCapture.run(windowNumber: sheet.windowNumber, to: sheetPath),
            let base = (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap(NSBitmapImageRep.init(data:))?.cgImage,
            let top = (try? Data(contentsOf: URL(fileURLWithPath: sheetPath))).flatMap(NSBitmapImageRep.init(data:))?.cgImage,
            window.frame.width > 0,
            let context = CGContext(
                data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        // both pictures are in pixels of the same display; frames are in points with the origin bottom-left, like Core Graphics
        let scale = CGFloat(base.width) / window.frame.width
        context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        let origin = CGPoint(x: (sheet.frame.minX - window.frame.minX) * scale, y: (sheet.frame.minY - window.frame.minY) * scale)
        context.draw(top, in: CGRect(origin: origin, size: CGSize(width: top.width, height: top.height)))
        guard let image = context.makeImage() else { return false }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
    }
}
