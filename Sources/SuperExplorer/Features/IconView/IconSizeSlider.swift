import AppKit
import SuperExplorerCore
import SwiftUI

/// The icon-size slider at the right of the status bar, as in Finder: a small and a large picture glyph either side of a
/// small slider. Only there while the active pane shows icons.
struct IconSizeSlider: View {
    let context: WindowContext
    @Environment(\.statusIsMeasured) private var isMeasured
    /// The window's one slider: it comes and goes with the icon view (a click into the terminal beside the files, X28), never a new one.
    @State private var kept = KeptSlider()

    static let width: CGFloat = 96

    var body: some View {
        if context.model.activePane.viewMode == "icon" {
            HStack(spacing: 6) {
                Image(systemName: "photo").imageScale(.small).accessibilityHidden(true)
                if isMeasured {
                    Color.clear.frame(width: Self.width, height: 1)
                } else {
                    IconSizeSliderControl(size: IconViewPreferences.shared.iconSize, kept: kept)
                        .frame(width: Self.width)
                        .accessibilityLabel(String(localized: "Icon size"))
                        .accessibilityIdentifier("status.icon-size")
                }
                Image(systemName: "photo").imageScale(.large).accessibilityHidden(true)
            }
        }
    }
}

private final class KeptSlider {
    var slider: NSSlider?
}

/// A real mini `NSSlider` (what SwiftUI's `Slider` is underneath, but with an accessibility element the test driver and VoiceOver
/// both read the same way: role slider, label "Icon size", a value, a frame).
private struct IconSizeSliderControl: NSViewRepresentable {
    let size: CGFloat
    let kept: KeptSlider

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSlider {
        if let slider = kept.slider {
            slider.target = context.coordinator
            return slider
        }
        let slider = NSSlider(
            value: Double(size), minValue: Double(IconGridMetrics.minIconSize), maxValue: Double(IconGridMetrics.maxIconSize),
            target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.controlSize = .mini
        slider.isContinuous = true
        slider.setAccessibilityLabel(String(localized: "Icon size"))
        slider.setAccessibilityIdentifier("status.icon-size")
        slider.toolTip = String(localized: "Icon size")
        kept.slider = slider
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        if Int(slider.doubleValue.rounded()) != Int(size) { slider.doubleValue = Double(size) }
    }

    final class Coordinator: NSObject {
        @objc func changed(_ sender: NSSlider) {
            let preferences = IconViewPreferences.shared
            preferences.setIconSize(CGFloat(sender.doubleValue))
            // the mouse is up (or a key ended the change): write it now rather than after the debounce
            if NSApp.currentEvent?.type != .leftMouseDragged { preferences.saveNow() }
        }
    }
}
