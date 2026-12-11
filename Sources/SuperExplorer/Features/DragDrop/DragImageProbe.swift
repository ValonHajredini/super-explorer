import AppKit

/// **e2e only.** What the drag image AppKit made for a session is made of: one entry per dragged item with its frame and the pieces
/// (icon, name) it is drawn from. With `SE_DRAG_IMAGE_DIR` set the composite is written there as a PNG, so the drag image — which only
/// exists in the window server while a real drag runs — can be looked at.
@MainActor
enum DragImageProbe {
    static func describe(_ session: NSDraggingSession, in view: NSView?) -> [[String: Any]] {
        var items: [[String: Any]] = []
        var composite: [(NSImage, NSRect)] = []
        session.enumerateDraggingItems(options: [], for: view, classes: [NSURL.self], searchOptions: [:]) { item, index, _ in
            let frame = item.draggingFrame
            let parts = item.imageComponents ?? []
            items.append([
                "index": index, "x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height,
                "components": parts.map { "\($0.key.rawValue) \(Int($0.frame.width))x\(Int($0.frame.height))" },
            ])
            for part in parts {
                guard let contents = part.contents else { continue }
                let image: NSImage? = (contents as? NSImage) ?? (CFGetTypeID(contents as CFTypeRef) == CGImage.typeID ? NSImage(cgImage: contents as! CGImage, size: part.frame.size) : nil)
                if let image { composite.append((image, part.frame.offsetBy(dx: frame.minX, dy: frame.minY))) }
            }
        }
        if let dir = ProcessInfo.processInfo.environment["SE_DRAG_IMAGE_DIR"], !composite.isEmpty {
            let bounds = composite.map(\.1).reduce(composite[0].1) { $0.union($1) }
            let image = NSImage(size: bounds.size)
            image.lockFocus()
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: bounds.size).fill()
            for (piece, frame) in composite { piece.draw(in: frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)) }
            image.unlockFocus()
            if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("drag-image-\(Int(Date().timeIntervalSince1970 * 1000)).png"))
            }
        }
        return items
    }
}
