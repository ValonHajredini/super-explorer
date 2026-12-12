import AppKit
import SuperExplorerCore

extension TagColor {
    /// The system colour Finder's tag of this colour is drawn in. Semantic `systemX` colours: they follow the appearance and the
    /// accessibility settings (Increase Contrast), unlike `NSWorkspace.fileLabelColors` (the legacy pastel label colours).
    /// `nil` = a tag without a colour.
    var nsColor: NSColor? {
        switch self {
        case .none: return nil
        case .gray: return .systemGray
        case .green: return .systemGreen
        case .purple: return .systemPurple
        case .blue: return .systemBlue
        case .yellow: return .systemYellow
        case .red: return .systemRed
        case .orange: return .systemOrange
        }
    }
}

enum TagImages {
    /// A tag's round colour chip for menus and lists: a filled circle in the tag's colour, a ring for a tag without one.
    /// `size` in points. A template-free image drawn with system colours (re-drawn at display time, so it follows the appearance).
    static func chip(for tag: FinderTag, size: CGFloat = 12) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            if let color = tag.color.nsColor {
                color.setFill()
                circle.fill()
                NSColor.labelColor.withAlphaComponent(0.2).setStroke()
                circle.lineWidth = 0.5
                circle.stroke()
            } else {
                NSColor.tertiaryLabelColor.setStroke()
                circle.lineWidth = 1
                circle.stroke()
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
