import AppKit
import SwiftUI

/// The pictures of onboarding (`Resources/welcome/<name>-light.jpg` / `-dark.jpg`, copied into the bundle by `make app`): the band at the top of
/// Welcome's first four steps, the small one in Getting Started's last list and the band of the Finder import (FI1). They are decoration: hidden from accessibility, and a missing
/// file is never a crash or a hole — the place shows a plain system fill instead.
enum WelcomeArtwork {
    enum Name: String {
        case hero, find, look, work, done, favorites
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    /// The picture for this appearance, or `nil` when the bundle has none (a `swift run` build, a fork that dropped them).
    @MainActor static func image(_ name: Name, dark: Bool) -> NSImage? {
        let file = "\(name.rawValue)-\(dark ? "dark" : "light")"
        if let cached = cache[file] { return cached }
        guard let url = Bundle.main.url(forResource: file, withExtension: "jpg", subdirectory: "welcome"),
            let image = NSImage(contentsOf: url)
        else { return nil }
        cache[file] = image
        return image
    }
}

/// A picture filled into its frame (cropped, never stretched), light or dark by the window's effective appearance — it follows a change at
/// once. Without the file: the window's own background colour.
struct WelcomeArtworkImage: View {
    let name: WelcomeArtwork.Name
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            if let image = WelcomeArtwork.image(name, dark: scheme == .dark) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            } else {
                Rectangle().fill(.quaternary.opacity(0.4))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The band at the top of a Welcome step: 680 × 260, under the transparent title bar, its lower 40 points fading into the window's background
/// (a mask, so there is no edge in light or dark).
struct WelcomeBand: View {
    let name: WelcomeArtwork.Name
    var width = WelcomeWindowController.size.width
    var height = Self.height
    static let height: CGFloat = 260
    static let fade: CGFloat = 40

    var body: some View {
        WelcomeArtworkImage(name: name)
            .frame(width: width, height: height)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0), .init(color: .black, location: (height - Self.fade) / height),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
            )
            .accessibilityHidden(true)
            .accessibilityIdentifier("welcome.band")
    }
}
