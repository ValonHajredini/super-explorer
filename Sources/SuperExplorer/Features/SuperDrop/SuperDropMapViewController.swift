import AppKit
import SuperExplorerCore
import SwiftUI

/// The Super Drop pane: this computer in the middle, the others around it (NB1).
final class SuperDropMapViewController: NSViewController, FocusableContent {
    private let context: PaneContext
    private var host: NSHostingView<SuperDropMapView>?

    init(context: PaneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    var focusTarget: NSView { host ?? view }

    override func loadView() {
        // the pane's own material, like the unreadable-folder state: the content background the system draws under a list
        let root = NSVisualEffectView()
        root.material = .contentBackground
        root.blendingMode = .withinWindow
        root.state = .followsWindowActiveState
        let hosting = NSHostingView(rootView: SuperDropMapView(service: .shared))
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.setAccessibilityIdentifier("superdrop.map")
        root.addSubview(hosting)
        let safe = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            hosting.topAnchor.constraint(equalTo: safe.topAnchor),
            hosting.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            hosting.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
        ])
        host = hosting
        view = root
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if context.isActivePane, let host, view.window?.firstResponder == nil || view.window?.firstResponder === view.window {
            view.window?.makeFirstResponder(host)
        }
    }
}

// MARK: the map

struct SuperDropMapView: View {
    let service: SuperDropService

    private let nodeSize: CGFloat = 76
    private let meSize: CGFloat = 96

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let center = CGPoint(x: size.width / 2, y: size.height / 2 - (service.peers.isEmpty ? 24 : 0))
            ZStack {
                rings(center: center, size: size)
                if let me = service.me {
                    node(
                        id: me.id, name: me.name, system: String(localized: "This Mac"), subtitle: String(localized: "This Mac") + " · " + me.id.shortString, diameter: meSize,
                        isMe: true
                    )
                    .position(center)
                    ForEach(service.peers) { peer in
                        node(
                            id: peer.id, name: peer.hello.name, system: Self.systemName(peer.hello.os),
                            subtitle: Self.systemName(peer.hello.os) + " · " + peer.id.shortString, diameter: nodeSize, isMe: false
                        )
                        .position(Self.point(slot: peer.slot, center: center, size: size))
                    }
                }
                if service.peers.isEmpty { emptyState.position(x: size.width / 2, y: center.y + meSize / 2 + 78) }
            }
            .frame(width: size.width, height: size.height)
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .upArrow]) { _ in move(by: -1) }
        .onKeyPress(keys: [.rightArrow, .downArrow]) { _ in move(by: 1) }
        .onKeyPress(.escape) { service.select(nil); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Super Drop map"))
        .animation(.default, value: service.peers.map(\.id))
    }

    // MARK: places

    /// Two ellipses are drawn behind the nodes (the first ring's and the second's); more rings follow the same step.
    private static func radii(ring: Int, size: CGSize) -> CGSize {
        let first = CGSize(width: min(size.width * 0.27, 300), height: min(size.height * 0.27, 190))
        let step = 1 + 0.55 * Double(ring)
        // never past the pane: a node must stay inside it
        return CGSize(
            width: min(first.width * step, size.width / 2 - 56), height: min(first.height * step, size.height / 2 - 56))
    }

    private static func point(slot: Int, center: CGPoint, size: CGSize) -> CGPoint {
        let position = SuperDropMapSlots.position(of: slot)
        let radii = radii(ring: position.ring, size: size)
        let turn = SuperDropMapSlots.angle(of: slot) * 2 * .pi
        return CGPoint(x: center.x + CGFloat(sin(turn)) * max(radii.width, 0), y: center.y - CGFloat(cos(turn)) * max(radii.height, 0))
    }

    private func rings(center: CGPoint, size: CGSize) -> some View {
        let count = max(2, (service.peers.map { SuperDropMapSlots.position(of: $0.slot).ring }.max() ?? 0) + 1)
        return ZStack {
            ForEach(0..<count, id: \.self) { ring in
                let r = Self.radii(ring: ring, size: size)
                Ellipse()
                    .stroke(.quaternary, lineWidth: 1)
                    .frame(width: max(r.width, 0) * 2, height: max(r.height, 0) * 2)
                    .position(center)
            }
        }
        .accessibilityHidden(true)
    }

    // MARK: nodes

    private func node(id: SuperDropID, name: String, system: String, subtitle: String, diameter: CGFloat, isMe: Bool) -> some View {
        let selected = service.selected == id
        return Button {
            service.select(isMe ? nil : id)
        } label: {
            VStack(spacing: 6) {
                SuperDropPicture(id: id)
                    .frame(width: diameter * 0.52, height: diameter * 0.52)
                    .frame(width: diameter, height: diameter)
                    .modifier(DiscBackground(selected: selected, isMe: isMe))
                Text(name)
                    .font(isMe ? .headline : .subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: 150)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            isMe
                ? String(localized: "\(name), this Mac, ID \(id.shortString)")
                : String(localized: "\(name), \(system), ID \(id.shortString)")
        )
        .accessibilityIdentifier(isMe ? "superdrop.me" : "superdrop.peer:\(id.string)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(String(localized: "ID \(id.string)"))
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text(String(localized: "Looking for computers…")).font(.title3.weight(.medium))
            Text(
                service.problem != nil && !service.advertising && !service.browsing
                    ? String(localized: "Super Drop can’t look around. Allow Local Network access for Super Explorer in System Settings ▸ Privacy & Security.")
                    : String(localized: "Open Super Drop on another computer on this network.")
            )
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 360)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))  // the rings run behind it, not through the words
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("superdrop.empty")
    }

    static func systemName(_ os: SuperDropOS) -> String {
        switch os {
        case .mac: String(localized: "Mac")
        case .windows: String(localized: "Windows")
        case .other: String(localized: "Computer")
        }
    }

    /// ← ↑ and → ↓ walk the computers in the order of their places.
    private func move(by step: Int) -> KeyPress.Result {
        let ids = service.peers.map(\.id)
        guard !ids.isEmpty else { return .ignored }
        let index = service.selected.flatMap { ids.firstIndex(of: $0) }
        let next = index.map { ($0 + step + ids.count) % ids.count } ?? (step > 0 ? 0 : ids.count - 1)
        service.select(ids[next])
        return .handled
    }
}

/// The disc behind a computer's picture: glass on macOS 26 (it floats over the map), the material of a card before.
private struct DiscBackground: ViewModifier {
    let selected: Bool
    let isMe: Bool

    func body(content: Content) -> some View {
        let ring = Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .circle).overlay(ring)
        } else {
            content.background(.regularMaterial, in: .circle).overlay(Circle().strokeBorder(.separator, lineWidth: 0.5)).overlay(ring)
        }
    }
}

/// A computer's picture (rule book §4): a 5 × 5 mirrored pattern in one of eight system colours, both made from the ID alone, so every
/// app draws the same picture for the same computer.
struct SuperDropPicture: View {
    let id: SuperDropID

    var body: some View {
        let picture = SuperDropIdenticon(id: id)
        Canvas { context, size in
            let cell = min(size.width, size.height) / 5
            let origin = CGPoint(x: (size.width - cell * 5) / 2, y: (size.height - cell * 5) / 2)
            for (row, line) in picture.cells.enumerated() {
                for (column, on) in line.enumerated() where on {
                    let rect = CGRect(x: origin.x + CGFloat(column) * cell, y: origin.y + CGFloat(row) * cell, width: cell, height: cell)
                    context.fill(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: cell * 0.18), with: .color(Self.color(picture.hueIndex)))
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// The eight named system colours of `SuperDropIdenticon.hueNames`.
    static func color(_ index: Int) -> Color {
        [Color.red, .orange, .yellow, .green, .teal, .blue, .purple, .pink][index % 8]
    }
}
