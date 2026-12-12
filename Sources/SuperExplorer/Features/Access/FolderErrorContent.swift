import SuperExplorerCore
import SwiftUI

/// The empty state of a folder that cannot be listed: the system's own `ContentUnavailableView` (symbol, title, one sentence about
/// the folder, what to do about it, and — when macOS is what says no — an **Open Privacy Settings** button). Stock controls, system
/// colours and fonts: it looks like the empty states of the apps macOS ships.
struct FolderErrorContent: View {
    let error: FolderErrorView
    let openPrivacySettings: () -> Void

    var body: some View {
        // a pane of a split tab can be far smaller than the whole empty state (SP1: down to 240 × 160 with its toolbar and strip):
        // what says why and what to do stays on screen — the symbol and the small print go first, and only then does it scroll
        ViewThatFits(in: .vertical) {
            full
            compact
            ScrollView { compact }
                .scrollBounceBehavior(.basedOnSize)
        }
        // no background here: the controller's AppKit view draws the list's (a SwiftUI `Color(nsColor:)` is not tinted by the wallpaper
        // in dark mode the way AppKit's own content background is — the pane would look different from the list it replaced)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var full: some View {
        ContentUnavailableView {
            Label(error.title, systemImage: error.symbol)
                .accessibilityIdentifier("access.title")
        } description: {
            VStack(spacing: 6) {
                message
                if let hint = error.hint {
                    Text(hint)
                        .accessibilityIdentifier("access.hint")
                }
                if let technical = error.technical {
                    Text(technical)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityIdentifier("access.technical")
                }
            }
        } actions: {
            button
        }
    }

    /// The sentence and the button, nothing else.
    private var compact: some View {
        VStack(spacing: 8) {
            message
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            button
        }
        .multilineTextAlignment(.center)
        .padding(8)
        .frame(maxWidth: .infinity)
    }

    private var message: some View {
        Text(error.message)
            .accessibilityIdentifier("access.message")
    }

    @ViewBuilder private var button: some View {
        if error.privacy != nil {
            Button(String(localized: "Open Privacy Settings"), action: openPrivacySettings)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("access.open-privacy-settings")
        }
    }
}
