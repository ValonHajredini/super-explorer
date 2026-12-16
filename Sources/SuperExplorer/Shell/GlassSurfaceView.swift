import AppKit
import SwiftUI

/// A small floating surface (a capsule in the title bar, a card over a picture, the path suggestions): the system's Liquid Glass
/// (`NSGlassEffectView`) on macOS 26, and on macOS 15, which has no glass, the stock vibrancy material the system uses for its own
/// floating bars (`NSVisualEffectView`, `.popover`). Same words as `NSGlassEffectView` — `contentView`, `cornerRadius`, `tintColor` —
/// so a feature builds one surface and runs on both.
class GlassSurfaceView: NSView {
    private let backing: NSView

    override init(frame: NSRect) {
        if #available(macOS 26, *) {
            backing = NSGlassEffectView()
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .withinWindow
            material.state = .active
            material.wantsLayer = true
            material.layer?.masksToBounds = true
            backing = material
        }
        super.init(frame: frame)
        backing.frame = bounds
        backing.autoresizingMask = [.width, .height]
        addSubview(backing)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The view the glass (or the material) holds; it fills the surface.
    var contentView: NSView? {
        didSet {
            guard contentView !== oldValue else { return }
            if #available(macOS 26, *), let glass = backing as? NSGlassEffectView {
                glass.contentView = contentView
                return
            }
            oldValue?.removeFromSuperview()
            guard let contentView else { return }
            backing.addSubview(contentView)
            contentView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                contentView.leadingAnchor.constraint(equalTo: backing.leadingAnchor),
                contentView.trailingAnchor.constraint(equalTo: backing.trailingAnchor),
                contentView.topAnchor.constraint(equalTo: backing.topAnchor),
                contentView.bottomAnchor.constraint(equalTo: backing.bottomAnchor),
            ])
        }
    }

    var cornerRadius: CGFloat = 0 {
        didSet {
            if #available(macOS 26, *), let glass = backing as? NSGlassEffectView {
                glass.cornerRadius = cornerRadius
            } else {
                backing.layer?.cornerRadius = cornerRadius
            }
        }
    }

    /// Glass takes a tint; the macOS 15 material has none (a feature that needs a colour on both draws its own fill, as the Update capsule does).
    var tintColor: NSColor? {
        didSet {
            if #available(macOS 26, *), let glass = backing as? NSGlassEffectView { glass.tintColor = tintColor }
        }
    }

    /// The glass reacts to the pointer (macOS 27 and later); nothing to do elsewhere.
    var effectIsInteractive = false {
        didSet {
            if #available(macOS 27, *), let glass = backing as? NSGlassEffectView { glass.effectIsInteractive = effectIsInteractive }
        }
    }

    /// For a surface in a window of its own (a panel), where the material blends with what is behind the window.
    func blendsBehindWindow() {
        (backing as? NSVisualEffectView)?.blendingMode = .behindWindow
    }
}

extension View {
    /// A capsule of system glass on macOS 26, of the stock material on macOS 15.
    @ViewBuilder func glassCapsule() -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}
