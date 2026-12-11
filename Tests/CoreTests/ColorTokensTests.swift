import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Colour tokens (ported from Hap's tokens.css)")
struct ColorTokensTests {
    @Test func everyTokenHasALightAndADarkValue() {
        // `Token.values` is an exhaustive switch returning both: a token without a dark value cannot compile. What can still
        // go wrong is a hand edit that leaves a placeholder, so check the values are real colours.
        #expect(Token.allCases.count >= 60)
        for token in Token.allCases {
            let v = token.values
            #expect((0...1).contains(v.light.alpha) && (0...1).contains(v.dark.alpha), "\(token.rawValue) alpha out of range")
            #expect(v.light.hex <= 0xFFFFFF && v.dark.hex <= 0xFFFFFF, "\(token.rawValue) is not a 24-bit colour")
        }
    }

    @Test func tokenNamesAreUniqueAndMatchTheCSSNames() {
        let names = Token.allCases.map(\.rawValue)
        #expect(Set(names).count == names.count)
        #expect(names.contains("text") && names.contains("accent-solid") && names.contains("sidebar-bg") && names.contains("bar-bg"))
    }

    @Test func theSurfacesAndTextFlipBetweenAppearances() {
        // the tokens that carry the dark mode: if one of these were equal in both, dark mode would be broken
        for token in [Token.text, .text2, .surface, .surfaceRaised, .sidebarBg, .titlebarBg, .barBg, .fieldBg, .border, .accent] {
            #expect(token.values.light != token.values.dark, "\(token.rawValue) is the same in light and dark")
        }
    }

    @Test func spotCheckValuesAgainstTheCSS() {
        #expect(Token.text.values.light == RGBA(0x1D1D1F) && Token.text.values.dark == RGBA(0xF5F5F7))
        #expect(Token.accent.values.light == RGBA(0x0A64D8) && Token.accent.values.dark == RGBA(0x0A84FF))
        #expect(Token.accentSolid.values.dark == RGBA(0x0A6CF0))  // white on #0A84FF would only be 3.7:1
        #expect(Token.surface.values.dark == RGBA(0x1E1E1E))
        #expect(Token.hover.values.light == RGBA(0x000000, alpha: 0.04) && Token.hover.values.dark == RGBA(0xFFFFFF, alpha: 0.07))
        #expect(Token.paper.values.light == Token.paper.values.dark, "the HTML preview page stays white in dark mode")
    }

    @Test func textOnTheAccentFillIsReadable() {
        // WCAG-ish: white on the solid accent must keep ≥ 4.5:1 in both appearances (the CSS comment says 4.7:1 in dark)
        func luminance(_ c: RGBA) -> Double {
            func channel(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * channel(c.red) + 0.7152 * channel(c.green) + 0.0722 * channel(c.blue)
        }
        for values in [Token.accentSolid.values.light, Token.accentSolid.values.dark] {
            let ratio = (luminance(RGBA(0xFFFFFF)) + 0.05) / (luminance(values) + 0.05)
            #expect(ratio >= 4.5, "white on #\(String(values.hex, radix: 16)) is only \(ratio):1")
        }
    }
}
