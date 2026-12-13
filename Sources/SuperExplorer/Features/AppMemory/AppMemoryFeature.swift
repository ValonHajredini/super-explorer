import AppKit
import SwiftUI

/// Under the sidebar's disk card: how much memory Super Explorer is using, and a button that opens the terminal.
final class AppMemoryFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "app-memory", order: 20, placement: .bottom,
                content: .view { ctx in AnyView(AppMemoryView(context: ctx)) }))

        app.testState.add(
            TestStateContribution(id: "app-memory") {
                let bytes = ProcessMemory.footprintBytes
                return ["bytes": bytes ?? -1, "text": bytes.map(AppMemoryView.text(bytes:)) ?? ""] as [String: Any]
            })
    }
}

/// "Memory: 182 MB" — the app's physical footprint, the number Activity Monitor shows in its Memory column (the shells
/// and the web content processes are processes of their own and are not in it) — and the terminal button. Read again every
/// 2 s while the sidebar is on screen.
struct AppMemoryView: View {
    let context: WindowContext
    @State private var onScreen = false
    @State private var bytes = ProcessMemory.footprintBytes

    static func text(bytes: Int64) -> String {
        String(localized: "Memory: \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory))")
    }

    var body: some View {
        HStack(spacing: 8) {
            if let bytes {
                Label(Self.text(bytes: bytes), systemImage: "memorychip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .help(String(localized: "Memory Super Explorer is using, as Activity Monitor counts it"))
                    .accessibilityIdentifier("sidebar.app-memory")
            }
            Spacer(minLength: 0)
            Button {
                CommandDispatcher.shared.run(commandID: "terminal.open-here", in: context.commandContext())
            } label: {
                Image(systemName: "terminal")
            }
            .help(String(localized: "Open Terminal Here (⌃`)"))
            .accessibilityLabel(String(localized: "Open Terminal Here"))
            .accessibilityIdentifier("sidebar.terminal")
        }
        .controlSize(.small)
        // as low as it can be: every point here is one the sidebar's list loses (the disk card above has its own margin)
        .padding(.horizontal, 16)
        .padding(.top, -6)
        .padding(.bottom, 6)
        .task(id: onScreen) {
            guard onScreen else { return }
            while !Task.isCancelled {
                bytes = ProcessMemory.footprintBytes
                try? await Task.sleep(for: .seconds(2), tolerance: .seconds(1))
            }
        }
        .background(OnScreenProbe(isOnScreen: $onScreen))
    }
}
