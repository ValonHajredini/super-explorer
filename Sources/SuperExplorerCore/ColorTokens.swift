// GENERATED from Hap's src/renderer/src/styles/tokens.css (light = :root, dark = prefers-color-scheme: dark).
// Hand edits are fine afterwards — this file is the single home of colour literals. Terminal (--term-*) tokens and
// shadows are not ported yet (TM1 adds the former; shadows come from system materials).

import Foundation

/// An sRGB colour with alpha (0...1).
public struct RGBA: Sendable, Equatable {
    public let hex: UInt32
    public let alpha: Double
    public init(_ hex: UInt32, alpha: Double = 1) { self.hex = hex; self.alpha = alpha }
    public var red: Double { Double((hex >> 16) & 0xFF) / 255 }
    public var green: Double { Double((hex >> 8) & 0xFF) / 255 }
    public var blue: Double { Double(hex & 0xFF) / 255 }
}

/// A colour with its light and dark value. Every token has BOTH by construction (`values` is an exhaustive
/// switch returning the pair), which is what "every token has a dark value" means; `CoreTests` also checks that
/// the tokens that must differ between appearances do.
public struct TokenValues: Sendable, Equatable {
    public let light: RGBA
    public let dark: RGBA
    init(_ light: UInt32, _ dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) {
        self.light = RGBA(light, alpha: lightAlpha)
        self.dark = RGBA(dark, alpha: darkAlpha)
    }
}

public enum Token: String, CaseIterable, Sendable {
    case text = "text"
    case text2 = "text-2"
    case text3 = "text-3"
    case textIcon = "text-icon"
    case surface = "surface"
    case surfaceRaised = "surface-raised"
    case sidebarBg = "sidebar-bg"
    case titlebarBg = "titlebar-bg"
    case barBg = "bar-bg"
    case fieldBg = "field-bg"
    case paneHeader = "pane-header"
    case paper = "paper"
    case border = "border"
    case borderStrong = "border-strong"
    case borderField = "border-field"
    case borderSoft = "border-soft"
    case borderButton = "border-button"
    case dashed = "dashed"
    case divider = "divider"
    case segmentBg = "segment-bg"
    case segmentThumb = "segment-thumb"
    case mark = "mark"
    case dangerText = "danger-text"
    case hover = "hover"
    case hoverStrong = "hover-strong"
    case accent = "accent"
    case accentSolid = "accent-solid"
    case accentSoft = "accent-soft"
    case accentLink = "accent-link"
    case accentLight = "accent-light"
    case accentTint = "accent-tint"
    case tintBorder = "tint-border"
    case tintText = "tint-text"
    case tintHover = "tint-hover"
    case accentHover = "accent-hover"
    case dropBg = "drop-bg"
    case dropPane = "drop-pane"
    case onAccent = "on-accent"
    case focusRing = "focus-ring"
    case folder = "folder"
    case folderTab = "folder-tab"
    case folderSelected = "folder-selected"
    case docBg = "doc-bg"
    case docEdge = "doc-edge"
    case danger = "danger"
    case green = "green"
    case orange = "orange"
    case blue = "blue"
    case purple = "purple"
    case grey = "grey"
    case mediaBg = "media-bg"
    case pillBg = "pill-bg"
    case pillText = "pill-text"
    case pillText2 = "pill-text-2"
    case tileBg = "tile-bg"
    case aliasBadgeBg = "alias-badge-bg"
    case aliasBadgeFg = "alias-badge-fg"
    case scrim = "scrim"
    case scrimQl = "scrim-ql"
    case sheetBg = "sheet-bg"
    case appIconBg = "app-icon-bg"
    case appIconRing = "app-icon-ring"

    public var values: TokenValues {
        switch self {
        case .appIconBg: return TokenValues(0xFFFFFF, 0xFFFFFF, lightAlpha: 0, darkAlpha: 0.16)
        case .appIconRing: return TokenValues(0xFFFFFF, 0xFFFFFF, lightAlpha: 0, darkAlpha: 0.34)
        case .text: return TokenValues(0x1D1D1F, 0xF5F5F7)
        case .text2: return TokenValues(0x6E6E73, 0xA1A1A6)
        case .text3: return TokenValues(0xAEAEB2, 0x707076)
        case .textIcon: return TokenValues(0x3A3A3C, 0xD1D1D6)
        case .surface: return TokenValues(0xFFFFFF, 0x1E1E1E)
        case .surfaceRaised: return TokenValues(0xFFFFFF, 0x2C2C2E)
        case .sidebarBg: return TokenValues(0xF5F5F7, 0x2A2A2C)
        case .titlebarBg: return TokenValues(0xECECEE, 0x323235)
        case .barBg: return TokenValues(0xFAFAFB, 0x262628)
        case .fieldBg: return TokenValues(0xF2F2F5, 0x2E2E31)
        case .paneHeader: return TokenValues(0xF7F7F9, 0x29292B)
        case .paper: return TokenValues(0xFFFFFF, 0xFFFFFF)
        case .border: return TokenValues(0xE5E5EA, 0x38383A)
        case .borderStrong: return TokenValues(0xD9D9DE, 0x454548)
        case .borderField: return TokenValues(0xE1E1E6, 0x3E3E41)
        case .borderSoft: return TokenValues(0xEFEFF2, 0x2F2F31)
        case .borderButton: return TokenValues(0xD2D2D7, 0x4C4C50)
        case .dashed: return TokenValues(0xC7C7CC, 0x5A5A5E)
        case .divider: return TokenValues(0xDCDCE0, 0x48484B)
        case .segmentBg: return TokenValues(0xEBEBEF, 0x2E2E31)
        case .segmentThumb: return TokenValues(0xFFFFFF, 0x5C5C60)
        case .mark: return TokenValues(0xFFE58A, 0x6B5A14)
        case .dangerText: return TokenValues(0xC4262B, 0xFF6A61)
        case .hover: return TokenValues(0x000000, 0xFFFFFF, lightAlpha: 0.04, darkAlpha: 0.07)
        case .hoverStrong: return TokenValues(0x000000, 0xFFFFFF, lightAlpha: 0.07, darkAlpha: 0.12)
        case .accent: return TokenValues(0x0A64D8, 0x0A84FF)
        case .accentSolid: return TokenValues(0x0A64D8, 0x0A6CF0)
        case .accentSoft: return TokenValues(0xDCE6F5, 0x1F4170)
        case .accentLink: return TokenValues(0x0A5FCC, 0x5EADFF)
        case .accentLight: return TokenValues(0x74A9EE, 0x64A8FF)
        case .accentTint: return TokenValues(0xE8F1FD, 0x172B46)
        case .tintBorder: return TokenValues(0xC9DDF8, 0x2B4F80)
        case .tintText: return TokenValues(0x0A4FA8, 0x7CBAFF)
        case .tintHover: return TokenValues(0xDCEBFC, 0x1E3B61)
        case .accentHover: return TokenValues(0x0958C2, 0x0A5FD6)
        case .dropBg: return TokenValues(0xF2F7FE, 0x15283F)
        case .dropPane: return TokenValues(0x0A64D8, 0x0A84FF, lightAlpha: 0.04, darkAlpha: 0.08)
        case .onAccent: return TokenValues(0xFFFFFF, 0xFFFFFF)
        case .focusRing: return TokenValues(0xDCE6F5, 0x0A84FF)
        case .folder: return TokenValues(0x5AA6F0, 0x4A9BEC)
        case .folderTab: return TokenValues(0x4A97E4, 0x3A89DC)
        case .folderSelected: return TokenValues(0xCFE3FB, 0xCFE3FB)
        case .docBg: return TokenValues(0xFFFFFF, 0xE9E9EE)
        case .docEdge: return TokenValues(0xBDBDC2, 0x6E6E73)
        case .danger: return TokenValues(0xE5484D, 0xFF453A)
        case .green: return TokenValues(0x2E9E6A, 0x30D158)
        case .orange: return TokenValues(0xD9822B, 0xFF9F0A)
        case .blue: return TokenValues(0x2F6FDB, 0x0A84FF)
        case .purple: return TokenValues(0x8E6BD8, 0xBF5AF2)
        case .grey: return TokenValues(0x8E8E93, 0x98989D)
        case .mediaBg: return TokenValues(0x1D1D1F, 0x000000)
        case .pillBg: return TokenValues(0x1D1D1F, 0x505054)
        case .pillText: return TokenValues(0xFFFFFF, 0xFFFFFF)
        case .pillText2: return TokenValues(0xC7C7CC, 0xD1D1D6)
        case .tileBg: return TokenValues(0x3A3A3C, 0x636366)
        case .aliasBadgeBg: return TokenValues(0xFFFFFF, 0xFFFFFF)
        case .aliasBadgeFg: return TokenValues(0x1D1D1F, 0x1D1D1F)
        case .scrim: return TokenValues(0x1C1C20, 0x000000, lightAlpha: 0.32, darkAlpha: 0.5)
        case .scrimQl: return TokenValues(0x101014, 0x000000, lightAlpha: 0.58, darkAlpha: 0.72)
        case .sheetBg: return TokenValues(0xFAFAFC, 0x2C2C2E)
        }
    }
}
