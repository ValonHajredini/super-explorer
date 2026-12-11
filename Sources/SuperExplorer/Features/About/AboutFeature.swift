import AppKit
import SuperExplorerCore

/// App menu ▸ About Super Explorer (R2): the system's own About panel — the app icon, the name, "Version 0.1.0 (212)", one line of
/// credits and the copyright line. No custom window: `NSApp.orderFrontStandardAboutPanel(options:)` draws it, with the words
/// from `AboutInfo` (read from the bundle's Info.plist, which `make app` / `make dmg` stamp from the VERSION file).
final class AboutFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.testState.add(
            TestStateContribution(id: "about") {
                let info = AboutPanel.info
                return [
                    "name": info.name, "version": info.version, "build": info.build ?? NSNull(), "versionLine": info.versionLine,
                    "credits": info.credits, "copyright": info.copyright, "panelVisible": AboutPanel.window?.isVisible ?? false,
                    // the panel is a window of its own: the driver reaches it by number (`app.overlay(number)`)
                    "windowNumber": AboutPanel.window.map { $0.isVisible ? $0.windowNumber : 0 } ?? 0,
                ] as [String: Any]
            })
    }
}

enum AboutPanel {
    static var info: AboutInfo { AboutInfo(info: Bundle.main.infoDictionary) }

    /// What `orderFrontStandardAboutPanel(options:)` is told: the name, the version and the build, the credits line and the copyright.
    /// The icon is the app's own (`NSApp.applicationIconImage`, the bundle's icon.icns), which the panel takes by itself.
    static func options(for info: AboutInfo) -> [NSApplication.AboutPanelOptionKey: Any] {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        let credits = NSAttributedString(
            string: info.credits,
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor, .paragraphStyle: centred,
            ])
        var options: [NSApplication.AboutPanelOptionKey: Any] = [
            .applicationName: info.name,
            .applicationVersion: info.version,
            .credits: credits,
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): info.copyright,
        ]
        if let build = info.build { options[.version] = build }
        return options
    }

    static func show() {
        let before = Set(NSApp.windows.map { ObjectIdentifier($0) })
        NSApp.orderFrontStandardAboutPanel(options: options(for: info))
        // AppKit makes the panel on the first call and keeps it: it is the one new panel
        if panel == nil { panel = NSApp.windows.first { !before.contains(ObjectIdentifier($0)) && $0 is NSPanel } }
    }

    private static weak var panel: NSWindow?

    /// The system's About panel, once `show` has made it.
    static var window: NSWindow? { panel }
}

extension AppDelegate {
    /// App menu ▸ About Super Explorer.
    @objc func showAbout(_ sender: Any?) { AboutPanel.show() }
}
