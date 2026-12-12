import AppKit
import SwiftUI

/// The small notice that says a pane stepped away from a folder that vanished: "Followed “Old” to “New”" /
/// "“Old” was moved or deleted". A custom floating surface, so it is the system's glass (`glassEffect`), a capsule at the bottom of
/// the content, gone by itself after a few seconds. Clicks fall through everywhere but on the notice itself.
final class VanishedNoticeController: NSViewController {
    /// How long a notice stays.
    static let lifetime: Duration = .seconds(5)

    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var hideTask: Task<Void, Never>?
    /// Every message shown, oldest first (the test driver reports it).
    private(set) var shownMessages: [String] = []
    /// The message on screen now; `nil` = none.
    private(set) var current: String?

    override func loadView() {
        let root = PassthroughView()
        host.translatesAutoresizingMaskIntoConstraints = false
        host.isHidden = true
        root.addSubview(host)
        NSLayoutConstraint.activate([
            // the safe area is what the sidebar, the toolbar and the status bar leave: the notice sits in the middle of the file
            // area (where the empty state is centred too), not of the whole window
            host.centerXAnchor.constraint(equalTo: root.safeAreaLayoutGuide.centerXAnchor),
            host.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            host.leadingAnchor.constraint(greaterThanOrEqualTo: root.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            host.trailingAnchor.constraint(lessThanOrEqualTo: root.safeAreaLayoutGuide.trailingAnchor, constant: -16),
        ])
        view = root
    }

    isolated deinit { hideTask?.cancel() }

    func show(_ message: String) {
        current = message
        shownMessages.append(message)
        host.rootView = AnyView(VanishedNoticeView(text: message))
        host.isHidden = false
        // VoiceOver says it too: the pane moved without the user asking. Only the tab that shows speaks — a folder open in five
        // tabs steps five panes (one notice each, in its own window), and is announced once
        if view.window?.isVisible == true {
            NSAccessibility.post(
                element: NSApp as Any, notification: .announcementRequested,
                userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.lifetime)
            guard !Task.isCancelled else { return }
            self?.current = nil
            self?.host.isHidden = true
        }
    }
}

private struct VanishedNoticeView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            // one line whatever the folder is called: a long name loses its middle, the capsule never grows into a block of text
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .accessibilityIdentifier("vanished.notice")
    }
}
