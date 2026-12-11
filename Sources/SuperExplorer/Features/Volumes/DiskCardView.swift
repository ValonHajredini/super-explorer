import AppKit
import SuperExplorerCore
import SwiftUI

/// The card pinned to the bottom of the sidebar: the volume the active pane's folder lives on, how full it is (the system's
/// capacity bar) and "120 GB available of 494 GB". It re-reads the free space when the pane goes somewhere and every 30 s
/// while the sidebar is on screen.
struct DiskCardView: View {
    let context: WindowContext
    @State private var onScreen = false

    var body: some View {
        let store = VolumesStore.shared
        let folder = context.model.activePane.path
        let volume = store.volume(for: folder)
        Group {
            if let volume, let fraction = volume.usedFraction, let caption = DiskUsage.caption(available: volume.available, total: volume.total) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(volume.name, systemImage: volume.symbol)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .accessibilityIdentifier("sidebar.disk-card.name")
                    if let bar = DiskCardSeams.shared.bar?(context, volume) {
                        bar  // FS1: the same bar with the folder's slice in it
                    } else {
                        Gauge(value: fraction) { EmptyView() }
                            .gaugeStyle(.linearCapacity)
                            .tint(.accentColor)
                            .accessibilityLabel(String(localized: "\(volume.name) capacity"))
                            .accessibilityValue(String(localized: "\(Int((fraction * 100).rounded())) percent used"))
                    }
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("sidebar.disk-card.caption")
                    if let footer = DiskCardSeams.shared.footer?(context, volume) { footer }  // FS1: "Selected folder · Documents · 3.2 GB"
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .task(id: folder) { await store.refreshCapacity(for: folder) }
        // the 30 s tick runs only while the card can be seen: a window that is minimised, hidden, covered or whose sidebar is
        // collapsed wakes nothing, and the number is read again the moment it is back
        .task(id: onScreen) {
            guard onScreen else { return }
            while !Task.isCancelled {
                await store.refreshCapacity(for: context.model.activePane.path)
                try? await Task.sleep(for: .seconds(30), tolerance: .seconds(5))
            }
        }
        .background(OnScreenProbe(isOnScreen: $onScreen))
    }
}

/// Tells a SwiftUI view whether it can be seen right now: its window is on screen (not minimised, not hidden with the app,
/// not fully covered — `NSWindow.occlusionState`) and no ancestor is hidden (a collapsed sidebar). SwiftUI's own
/// `onAppear` / `.task` know none of that: a view in a minimised window still "appears". Put it in a `.background`.
struct OnScreenProbe: NSViewRepresentable {
    @Binding var isOnScreen: Bool

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = { visible in
            if isOnScreen != visible { isOnScreen = visible }
        }
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {}

    final class ProbeView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if let window {
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.report() }
                }
            }
            report()
        }

        override func viewDidHide() {
            super.viewDidHide()
            report()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            report()
        }

        private func report() {
            let visible = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
            // not inside the view update that moved us into the window
            Task { @MainActor [weak self] in self?.onChange?(visible) }
        }
    }
}
