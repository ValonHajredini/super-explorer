import AppKit
import SuperExplorerCore
import SwiftUI

/// Hap's colour tokens (SuperExplorerCore/ColorTokens.swift, ported from tokens.css, light + dark) as dynamic colours.
///
/// **System colours come first** (`NSColor.labelColor`, `.secondaryLabelColor`, `.controlBackgroundColor`, `.separatorColor`,
/// `.controlAccentColor`; SwiftUI `.primary` / `.secondary` / `.tint` / `.bar`): the owner's rule is native first, and a system
/// colour follows the user's accent colour, Increase Contrast and Reduce Transparency for free. Reach for a token only for a
/// colour macOS has no semantic colour for (Hap's file-kind colours, a drop-target highlight…). Nothing in the S0.1 window uses one.
/// Never a hex literal. The appearance follows macOS (or `SE_APPEARANCE`): these are dynamic colours.
extension Token {
    var nsColor: NSColor { TokenColors.shared.color(self) }
    var color: Color { Color(nsColor: nsColor) }
    var cgColor: CGColor { nsColor.cgColor }
}

private final class TokenColors {
    static let shared = TokenColors()
    private var cache: [Token: NSColor] = [:]

    func color(_ token: Token) -> NSColor {
        if let c = cache[token] { return c }
        let c = TokenColors.make(token.values)
        cache[token] = c
        return c
    }

    /// `nonisolated`: AppKit resolves a dynamic colour on whatever thread draws.
    private nonisolated static func make(_ values: TokenValues) -> NSColor {
        let light = values.light
        let dark = values.dark
        return NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
        }
    }
}

extension TokenValues {
    /// The sRGB value for an appearance (used by the e2e driver's `tokens` check and by tests).
    func rgba(dark isDark: Bool) -> RGBA { isDark ? dark : light }
}
