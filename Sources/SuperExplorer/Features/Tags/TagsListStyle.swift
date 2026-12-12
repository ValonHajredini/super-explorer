import AppKit
import SuperExplorerCore

/// Tags in the list view, through L1's row-style seam (`ListViewHooks.shared.rowStyles`): the coloured dots after the file's name
/// (`ListRowStyle.nameAccessory`, overlapping like Finder's, at most three) and the names in the Tags column (`columnText[.tags]`).
/// The list asks for every row that scrolls into view, so the answer is a cache lookup (`TagStore.tags(for:)` also queues the read of a
/// file it does not know yet and says so with `didChange` once it lands, which restyles the rows in place).
@MainActor
enum TagsListStyle {
    static let contributionID = "tags.list"
    private static var invalidating = false

    static func install() {
        ListViewHooks.shared.rowStyles.add(
            ListRowStyleContribution(id: contributionID, order: 50, style: { entry in style(for: entry.url) }))
        NotificationCenter.default.addObserver(forName: TagStore.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { invalidateSoon() }
        }
    }

    /// What the row of `url` looks like: `nil` (leave it) for a file without tags or whose tags are still being read.
    static func style(for url: URL) -> ListRowStyle? {
        guard let tags = TagStore.shared.tags(for: url), !tags.isEmpty else { return nil }
        var style = ListRowStyle()
        let names = TagStore.shared.accessibilityText(for: tags)
        style.columnText = [.tags: names]
        let colors = TagDots.colors(of: tags)
        if !colors.isEmpty {
            style.nameAccessory = TagImages.dots(colors)
            style.nameAccessoryLabel = String(localized: "Tags: \(names)")
        }
        return style
    }

    /// One restyle for a burst of changes (a batch of reads lands as several posts).
    private static func invalidateSoon() {
        guard !invalidating else { return }
        invalidating = true
        Task { @MainActor in
            invalidating = false
            ListViewHooks.shared.invalidateRowStyles()
        }
    }
}

extension TagImages {
    /// The dots of a file as one image (what a list row draws after the name): the same dots as `TagDotsView`, parted by a transparent
    /// ring — each dot is drawn with the rings of the dots above it cut out, so it needs no background colour and reads on a selected
    /// row too. The colours are system colours resolved when the image is drawn, so the image follows the appearance.
    static func dots(_ colors: [TagColor]) -> NSImage {
        let diameter = TagDotsView.diameter, step = TagDotsView.step, ring = TagDotsView.ring
        let size = NSSize(width: TagDotsView.width(forDots: colors.count), height: diameter + ring * 2)
        let image = NSImage(size: size, flipped: false) { rect in
            let boxes = colors.indices.map { NSRect(x: ring + CGFloat($0) * step, y: ring, width: diameter, height: diameter) }
            for (index, color) in colors.enumerated() {
                guard let fill = color.nsColor else { continue }
                NSGraphicsContext.saveGraphicsState()
                // the dots drawn after this one (further right, on top) leave a ring of nothing around themselves
                for later in boxes[(index + 1)...] {
                    let clip = NSBezierPath(rect: rect.insetBy(dx: -4, dy: -4))
                    clip.append(NSBezierPath(ovalIn: later.insetBy(dx: -ring, dy: -ring)))
                    clip.windingRule = .evenOdd
                    clip.addClip()
                }
                let path = NSBezierPath(ovalIn: boxes[index])
                fill.setFill()
                path.fill()
                NSColor.labelColor.withAlphaComponent(0.2).setStroke()
                path.lineWidth = 0.5
                path.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
