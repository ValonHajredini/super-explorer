import AppKit

/// The picture a tile of the icon grid drags (D1): the file's icon and its name on the selection's pill — what Finder drags — instead of
/// AppKit's default, the whole tile (the info line "3 bytes" / "2 items" included, no pill). AppKit stacks several tiles and adds the count
/// badge itself.
extension IconItem {
    override var draggingImageComponents: [NSDraggingImageComponent] {
        let tile = self.tile
        let bounds = tile.bounds
        // a tile is flipped (y grows downwards); dragging components are not
        func unflipped(_ rect: NSRect) -> NSRect { NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height) }

        var parts: [NSDraggingImageComponent] = []
        let pillRect = tile.pill.frame
        if pillRect.width > 0, pillRect.height > 0 {
            let name = tile.nameLabel.stringValue
            let appearance = tile.effectiveAppearance
            let pill = NSImage(size: pillRect.size, flipped: false) { rect in
                appearance.performAsCurrentDrawingAppearance {
                    NSColor.selectedContentBackgroundColor.setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                    let style = NSMutableParagraphStyle()
                    style.alignment = .center
                    style.lineBreakMode = .byTruncatingMiddle
                    let text = NSAttributedString(
                        string: name,
                        attributes: [.font: IconItemView.nameFont, .foregroundColor: NSColor.alternateSelectedControlTextColor, .paragraphStyle: style])
                    let height = ceil(text.size().height)
                    text.draw(in: NSRect(x: 4, y: (rect.height - height) / 2, width: rect.width - 8, height: height))
                }
                return true
            }
            let label = NSDraggingImageComponent(key: .label)
            label.contents = pill
            label.frame = unflipped(pillRect)
            parts.append(label)
        }
        if let image = tile.imageView.image {
            let icon = NSDraggingImageComponent(key: .icon)
            icon.contents = image
            icon.frame = unflipped(tile.iconRect)
            parts.append(icon)
        }
        return parts
    }
}
