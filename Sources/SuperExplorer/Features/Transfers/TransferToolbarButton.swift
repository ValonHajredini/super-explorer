import AppKit

/// The toolbar's transfers button: a progress ring (the `progress.indicator` symbol with its value set from everything that is running)
/// that is there only while a transfer is shown, like Safari's downloads button. Pressing it opens the popover with the list.
///
/// It reads the `@Observable` centre in its own `ObservationLoop`, so the window's toolbar refresh is not run for every progress tick.
@MainActor
final class TransferToolbarButton: NSButton {
    /// Every button there is (one per window's toolbar), so the popover can be anchored to the one of the window that asked.
    private static let all = NSHashTable<TransferToolbarButton>.weakObjects()

    static func button(for window: NSWindow?) -> TransferToolbarButton? {
        let buttons = all.allObjects.filter { $0.window != nil }
        return buttons.first { $0.window === window } ?? buttons.first
    }

    /// What the test driver is told about the buttons.
    static var testState: [[String: Any]] {
        all.allObjects.map { button in
            [
                "hidden": button.toolbarItem?.isHidden ?? true, "label": button.toolTip ?? "", "spinning": button.spinner != nil,
                "ring": button.shownRing.map { $0 as Any } ?? NSNull(), "inWindow": button.window != nil,
            ]
        }
    }

    weak var toolbarItem: NSToolbarItem?
    private var loop: ObservationLoop?
    private var spinner: Timer?
    private var spinPhase = 0
    /// The ring value on show (0…1), `nil` while it spins.
    private(set) var shownRing: Double?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 36, height: 28))
        bezelStyle = .toolbar
        imagePosition = .imageOnly
        isBordered = true
        target = self
        action = #selector(pressed(_:))
        setAccessibilityIdentifier("toolbar.transfers.progress")
        setAccessibilityLabel(String(localized: "Transfers"))
        Self.all.add(self)
        update()
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit {
        spinner?.invalidate()
        loop?.cancel()
    }

    @objc private func pressed(_ sender: Any?) {
        TransferPopover.shared.toggle(from: self)
    }

    // MARK: following the centre

    private func update() {
        let center = TransferCenter.shared
        let shown = center.visible
        toolbarItem?.isHidden = shown.isEmpty
        guard !shown.isEmpty else {
            stopSpinning()
            shownRing = nil
            return
        }
        let text = shown.count == 1 ? shown[0].title : String(localized: "\(shown.count) transfers")
        toolTip = text
        toolbarItem?.toolTip = text
        setAccessibilityLabel(text)
        if let fraction = center.overallFraction {
            stopSpinning()
            shownRing = fraction
            image = ring(fraction)
            setAccessibilityValue(String(localized: "\(Int((fraction * 100).rounded())) percent"))
        } else {
            // no honest percentage: the ring turns instead of claiming one
            shownRing = nil
            setAccessibilityValue(nil)
            startSpinning()
        }
    }

    private func ring(_ value: Double) -> NSImage? {
        NSImage(systemSymbolName: "progress.indicator", variableValue: max(0, min(1, value)), accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
    }

    private func startSpinning() {
        guard spinner == nil else { return }
        spinPhase = 0
        image = ring(0.1)
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.spinPhase = (self.spinPhase + 1) % 10
                self.image = self.ring(Double(self.spinPhase + 1) / 10)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        spinner = timer
    }

    private func stopSpinning() {
        spinner?.invalidate()
        spinner = nil
    }
}
