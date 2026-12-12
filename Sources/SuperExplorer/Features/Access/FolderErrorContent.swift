import SuperExplorerCore
import SwiftUI

/// The empty state of a folder that cannot be listed: the system's own `ContentUnavailableView` (symbol, title, one sentence about
/// the folder, what to do about it, and — when macOS is what says no — an **Open Privacy Settings** button). Stock controls, system
/// colours and fonts: it looks like the empty states of the apps macOS ships.
struct FolderErrorContent: View {
    let error: FolderErrorView
    let openPrivacySettings: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(error.title, systemImage: error.symbol)
                .accessibilityIdentifier("access.title")
        } description: {
            VStack(spacing: 6) {
                Text(error.message)
                    .accessibilityIdentifier("access.message")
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
            if error.privacy != nil {
                Button(String(localized: "Open Privacy Settings"), action: openPrivacySettings)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("access.open-privacy-settings")
            }
        }
        // no background here: the controller's AppKit view draws the list's (a SwiftUI `Color(nsColor:)` is not tinted by the wallpaper
        // in dark mode the way AppKit's own content background is — the pane would look different from the list it replaced)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
