import SuperExplorerCore
import SwiftUI

/// The one picture of steps 2 to 4: a small drawing of **this** window (title bar with a tab, the toolbar, the sidebar with the Drop Stack card,
/// the "Open here" bar, the file rows, the preview pane) in which the three things the step explains are in the accent colour and numbered
/// 1, 2, 3 like the rows under it. Everything else is quiet grey. It is drawn from system shapes and colours — light, dark, any accent colour
/// — never a screenshot. VoiceOver reads one sentence that says where the three things are.
struct WelcomePicture: View {
    let step: WelcomeStep

    static let size = CGSize(width: 420, height: 210)
    /// The width it is shown at (the artwork behind keeps its objects at the far left and right).
    static let shown: CGFloat = 386

    /// What each step points at.
    private enum Part: Hashable { case address, search, palette, preview, file, views, layout, dropStack, openHere }

    private var marked: [Part] {
        switch step {
        case .goStraightToIt: [.address, .search, .palette]
        case .seeAFile: [.preview, .file, .views]
        default: [.layout, .dropStack, .openHere]
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            window
            if step == .goStraightToIt { palette }
            ForEach(Array(marked.enumerated()), id: \.offset) { index, part in
                WelcomeBadge(number: index + 1, size: 16).position(Self.badge(part))
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        // drawn at 420 × 210, shown at 0.92: 386 × 193 points, inside the calm middle of the picture behind it
        .scaleEffect(Self.shown / Self.size.width)
        .frame(width: Self.shown, height: Self.size.height * Self.shown / Self.size.width)
        .background {
            // the shadow belongs to a plain shape behind, not to the drawing: a shadow on the drawing makes SwiftUI flatten it into a
            // 1x bitmap first, and its round outlines came out as octagons
            RoundedRectangle(cornerRadius: 10 * Self.shown / Self.size.width)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(description)
        .accessibilityIdentifier("welcome.picture")
    }

    private var description: String {
        switch step {
        case .goStraightToIt:
            String(localized: "A drawing of the window. 1: the address bar, in the toolbar. 2: the search button, at the right of the toolbar. 3: the command palette, a small panel in the middle of the window.")
        case .seeAFile:
            String(localized: "A drawing of the window. 1: the preview pane, at the right. 2: a selected file in the list. 3: the four views, in the toolbar.")
        default:
            String(localized: "A drawing of the window. 1: the layout switch for up to four panes, in the toolbar. 2: the Drop Stack card, at the top of the sidebar. 3: the Open here bar, above the files.")
        }
    }

    // MARK: geometry (the drawing is 420 × 210 points)

    private static func frame(_ part: Part) -> CGRect {
        switch part {
        case .address: CGRect(x: 56, y: 26, width: 192, height: 18)
        case .views: CGRect(x: 256, y: 26, width: 50, height: 18)
        case .layout: CGRect(x: 312, y: 26, width: 46, height: 18)
        case .search: CGRect(x: 364, y: 26, width: 18, height: 18)
        case .palette: CGRect(x: 110, y: 74, width: 200, height: 92)
        case .preview: CGRect(x: 318, y: 52, width: 96, height: 152)
        case .file: CGRect(x: 100, y: 120, width: 212, height: 14)
        case .dropStack: CGRect(x: 6, y: 56, width: 84, height: 44)
        case .openHere: CGRect(x: 100, y: 52, width: 212, height: 15)
        }
    }

    /// Where a badge sits: next to what it names, never on top of it — in the title bar's empty row above a toolbar item, at the
    /// corner of a pane or a card otherwise.
    private static func badge(_ part: Part) -> CGPoint {
        let f = frame(part)
        switch part {
        case .address, .search, .views, .layout: return CGPoint(x: f.midX, y: 10)
        case .palette: return CGPoint(x: f.minX - 2, y: f.minY - 2)
        case .preview: return CGPoint(x: f.minX - 2, y: f.minY + 12)
        case .file: return CGPoint(x: f.minX - 2, y: f.midY)
        case .dropStack: return CGPoint(x: f.maxX, y: f.maxY)
        case .openHere: return CGPoint(x: f.minX - 2, y: f.minY - 2)
        }
    }

    private func accent(_ part: Part) -> Bool { marked.contains(part) }

    // MARK: the window

    private var window: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .windowBackgroundColor))
            titleBar
            toolbar
            sidebar
            files
            previewPane
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.separator, lineWidth: 1)
        }
        .clipShape(.rect(cornerRadius: 10))
    }

    private var titleBar: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(.quaternary.opacity(0.5)).frame(width: 420, height: 22)
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(.quaternary).frame(width: 6, height: 6) }
            }
            .position(x: 24, y: 11)
            // the showing tab
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(nsColor: .windowBackgroundColor))
                .frame(width: 70, height: 16)
                .position(x: 86, y: 14)
            RoundedRectangle(cornerRadius: 1.5).fill(.tertiary).frame(width: 9, height: 7).position(x: 56, y: 14)
            Capsule().fill(.tertiary).frame(width: 30, height: 3).position(x: 91, y: 14)
            Image(systemName: "plus").font(.system(size: 7, weight: .semibold)).foregroundStyle(.tertiary).position(x: 132, y: 14)
        }
    }

    private var toolbar: some View {
        ZStack(alignment: .topLeading) {
            // back, forward
            ForEach(0..<2, id: \.self) { i in
                Circle().fill(.quaternary.opacity(0.7)).frame(width: 18, height: 18).position(x: 14 + CGFloat(i) * 22, y: 35)
            }
            capsule(.address, fill: .quaternary.opacity(0.7)) {
                HStack(spacing: 4) {
                    ForEach([26, 22, 34], id: \.self) { w in Capsule().fill(.tertiary).frame(width: CGFloat(w), height: 3) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
            }
            capsule(.views, fill: .quaternary.opacity(0.7)) { grid(columns: 4, mark: accent(.views)) }
            capsule(.layout, fill: .quaternary.opacity(0.7)) { grid(columns: 4, mark: accent(.layout)) }
            capsule(.search, fill: .quaternary.opacity(0.7)) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(accent(.search) ? Color.accentColor : Color.secondary.opacity(0.6))
            }
            Circle().fill(.quaternary.opacity(0.7)).frame(width: 18, height: 18).position(x: 396, y: 35)
            Divider().frame(width: 420).position(x: 210, y: 48)
        }
    }

    /// Four small marks in a capsule (the view switch and the layout switch).
    private func grid(columns: Int, mark: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(0..<columns, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(mark ? Color.accentColor.opacity(i == 1 ? 1 : 0.55) : Color.secondary.opacity(0.4))
                    .frame(width: 6, height: 6)
            }
        }
    }

    private func capsule<Content: View>(_ part: Part, fill: some ShapeStyle, @ViewBuilder content: () -> Content) -> some View {
        let f = Self.frame(part)
        let on = accent(part)
        return ZStack {
            Capsule().fill(on ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(fill))
            if on { Capsule().strokeBorder(Color.accentColor, lineWidth: 1.5) }
            content()
        }
        .frame(width: f.width, height: f.height)
        .position(x: f.midX, y: f.midY)
    }

    private var sidebar: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(.quaternary.opacity(0.35)).frame(width: 94, height: 162).position(x: 47, y: 129)
            // the Drop Stack card: a dashed outline, with files in it when step 4 is about it
            let card = Self.frame(.dropStack)
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(accent(.dropStack) ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.1))
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(
                        accent(.dropStack) ? Color.accentColor : Color.secondary.opacity(0.5),
                        style: StrokeStyle(lineWidth: accent(.dropStack) ? 1.5 : 1, dash: [3, 2]))
                if step == .doMore {
                    HStack(spacing: -4) {
                        ForEach(0..<3, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color(nsColor: .controlBackgroundColor))
                                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 0.8))
                                .frame(width: 14, height: 18)
                                .rotationEffect(.degrees(Double(i - 1) * 9))
                        }
                    }
                } else {
                    Image(systemName: "square.on.square.dashed").font(.system(size: 13)).foregroundStyle(.tertiary)
                }
            }
            .frame(width: card.width, height: card.height)
            .position(x: card.midX, y: card.midY)
            // a few places
            ForEach(0..<5, id: \.self) { i in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(.tertiary).frame(width: 8, height: 8)
                    Capsule().fill(.quaternary).frame(width: CGFloat([34, 28, 38, 30, 36][i]), height: 4)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .frame(width: 94, height: 10)
                .position(x: 47, y: 114 + CGFloat(i) * 15)
            }
        }
    }

    private var files: some View {
        ZStack(alignment: .topLeading) {
            // "Open here" bar
            let bar = Self.frame(.openHere)
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(accent(.openHere) ? Color.accentColor.opacity(0.14) : Color.clear)
                HStack(spacing: 5) {
                    Capsule().fill(.quaternary).frame(width: 26, height: 3.5)
                    Capsule().fill(accent(.openHere) ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.18)).frame(width: 40, height: 9)
                    Capsule().fill(accent(.openHere) ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.18)).frame(width: 30, height: 9)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                if accent(.openHere) {
                    RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 1.5)
                }
            }
            .frame(width: bar.width, height: bar.height)
            .position(x: bar.midX, y: bar.midY)

            if step == .doMore {
                splitPanes
            } else {
                rows
            }
        }
    }

    /// The file rows of steps 2 and 3. In step 3 the third one is selected (accent) — the file Quick Look and the preview are about.
    private var rows: some View {
        ZStack(alignment: .topLeading) {
            // column header
            HStack(spacing: 0) {
                Capsule().fill(.quaternary).frame(width: 26, height: 3.5)
                Spacer(minLength: 0)
                Capsule().fill(.quaternary).frame(width: 34, height: 3.5)
            }
            .padding(.horizontal, 8)
            .frame(width: 212, height: 12)
            .position(x: 206, y: 77)
            ForEach(0..<6, id: \.self) { i in
                let selected = step == .seeAFile && i == 2
                ZStack {
                    if selected {
                        RoundedRectangle(cornerRadius: 4).fill(Color.accentColor.opacity(0.18))
                        RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: 1.5)
                    }
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: i < 2 ? 2 : 1.5)
                            .fill(i < 2 ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.35))
                            .frame(width: i < 2 ? 10 : 8, height: 8)
                        Capsule().fill(.tertiary).frame(width: CGFloat([44, 36, 52, 40, 48, 34][i]), height: 4)
                        Spacer(minLength: 0)
                        Capsule().fill(.quaternary).frame(width: 30, height: 3.5)
                    }
                    .padding(.horizontal, 8)
                }
                .frame(width: 212, height: 14)
                .position(x: 206, y: 95 + CGFloat(i) * 16)
            }
        }
    }

    /// Step 4: the file area split in four, each pane with its own few rows.
    private var splitPanes: some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<4, id: \.self) { i in
                let x = 100 + CGFloat(i % 2) * 108, y = 72 + CGFloat(i / 2) * 68
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(accent(.layout) ? Color.accentColor.opacity(0.07) : Color.secondary.opacity(0.06))
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(accent(.layout) ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.3), lineWidth: 1)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2).fill(.tertiary).frame(width: 7, height: 7)
                            Capsule().fill(.quaternary).frame(width: 38, height: 3.5)
                        }
                        ForEach(0..<3, id: \.self) { j in
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 1.5).fill(.tertiary).frame(width: 7, height: 7)
                                Capsule().fill(.quaternary).frame(width: CGFloat(26 + ((i + j) % 3) * 10), height: 3.5)
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(width: 104, height: 64)
                .position(x: x + 52, y: y + 32)
            }
        }
    }

    private var previewPane: some View {
        let f = Self.frame(.preview)
        let on = accent(.preview)
        return ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 5).fill(on ? Color.accentColor.opacity(0.08) : Color.secondary.opacity(0.06))
            RoundedRectangle(cornerRadius: 5).strokeBorder(on ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: on ? 1.5 : 0.8)
            VStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(step == .seeAFile ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.18))
                    .overlay {
                        Image(systemName: step == .seeAFile ? "photo" : "folder.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(step == .seeAFile ? Color.accentColor : Color.secondary.opacity(0.4))
                    }
                    .frame(width: 70, height: 56)
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(.tertiary).frame(width: 52, height: 4)
                    Capsule().fill(.quaternary).frame(width: 40, height: 3.5)
                    ForEach(0..<3, id: \.self) { i in
                        HStack {
                            Capsule().fill(.quaternary).frame(width: 18, height: 3)
                            Spacer(minLength: 0)
                            Capsule().fill(.quaternary).frame(width: CGFloat(24 + i * 4), height: 3)
                        }
                    }
                }
                .frame(width: 76)
            }
            .padding(.top, 10)
        }
        .frame(width: f.width, height: f.height)
        .position(x: f.midX, y: f.midY)
    }

    /// Step 2: the command palette, a small sheet in the middle.
    private var palette: some View {
        let f = Self.frame(.palette)
        return ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 9)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: 1.5)
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "command").font(.system(size: 8, weight: .semibold)).foregroundStyle(Color.accentColor)
                    Capsule().fill(.tertiary).frame(width: 40, height: 4)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                Divider()
                VStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { i in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(i == 0 ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.3))
                                .frame(width: 8, height: 8)
                            Capsule().fill(.tertiary).frame(width: CGFloat([70, 54, 62][i]), height: 4)
                            Spacer(minLength: 0)
                            Capsule().fill(.quaternary).frame(width: 18, height: 3.5)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 16)
                        .background(i == 0 ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 4))
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 6)
            }
        }
        .frame(width: f.width, height: f.height)
        .position(x: f.midX, y: f.midY)
    }
}
