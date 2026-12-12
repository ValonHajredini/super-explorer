import AppKit
import SuperExplorerCore

/// e2e only (`SE_E2E=1` + `SE_PREVIEW_PROBE=1`): a renderer that is everything the pane must cope with — a **plain**
/// `NSViewController` (no `PreviewRendering`, so it cannot refresh in place) whose view insists on being 2,000 points wide. It
/// claims `*.seprobe` files and counts itself, so `P1_PreviewPaneTests.aRendererIsAGuest` can prove the rules P2–P6 build on:
/// a controller is left alone while its file is unchanged, replaced (and the new one shown) when the file changes, let go of when
/// the selection moves on or the pane is away, and never makes the pane wider. Not registered in any other run.
final class PreviewProbeViewController: NSViewController {
    static let isEnabled: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["SE_E2E"] == "1" && env["SE_PREVIEW_PROBE"] == "1"
    }()

    private(set) static var made = 0
    private(set) static var loaded = 0
    private(set) static var live = 0
    private let serial: Int

    init() {
        Self.made += 1
        Self.live += 1
        serial = Self.made
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit { Self.live -= 1 }

    override func loadView() {
        Self.loaded += 1
        let root = NSView()
        let label = NSTextField(labelWithString: "probe \(serial)")
        label.setAccessibilityIdentifier("preview.probe")
        label.cell?.setAccessibilityIdentifier("preview.probe")  // the driver sees an AppKit control through its cell
        label.translatesAutoresizingMaskIntoConstraints = false
        // a view that wants far more room than the pane has, as hard as Auto Layout lets it ask
        let wide = NSView()
        wide.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(wide)
        root.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            label.topAnchor.constraint(equalTo: root.topAnchor),
            wide.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            wide.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            wide.topAnchor.constraint(equalTo: label.bottomAnchor),
            wide.heightAnchor.constraint(equalToConstant: 10),
            wide.widthAnchor.constraint(equalToConstant: 2_000),
        ])
        view = root
    }

    static func register(in app: AppRegistry) {
        guard isEnabled else { return }
        app.previewRenderers.add(
            PreviewRendererContribution(id: "preview.probe", order: 1, match: { $0.ext == "seprobe" ? 50 : 0 }, make: { _ in PreviewProbeViewController() }))
        app.testState.add(
            TestStateContribution(id: "preview-probe") { ["made": made, "loaded": loaded, "live": live] as [String: Any] })
    }
}
