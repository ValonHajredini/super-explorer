import Foundation
import SuperExplorerCore
import WebKit

/// What a page whose scripts run must not have, beyond what the Content-Security-Policy refuses: peer-to-peer connections (WebRTC
/// sends its packets past any policy, rule list and proxy), speculative connections, sound, permissions — and a process that stops
/// when the pane lets go of the page. The switches are WebKit's own preferences and feature flags, reached by name (they are not
/// public API): each is asked for first, so a macOS that no longer has one is left alone — `HTMLPreview.guardScript`, which is public
/// API, takes the same things away from the page's scripts.
@MainActor
enum HTMLLockdown {
    static func apply(to configuration: WKWebViewConfiguration) {
        let preferences = configuration.preferences
        for name in [
            "PeerConnectionEnabled", "MediaDevicesEnabled", "MediaStreamEnabled", "WebAudioEnabled", "SpeechRecognitionEnabled",
            "NotificationsEnabled", "HyperlinkAuditingEnabled", "DNSPrefetchingEnabled",
        ] where preferences.responds(to: NSSelectorFromString("_set\(name):")) {
            preferences.setValue(false, forKey: name)
        }
        disableFeatures(of: preferences)
        configuration.userContentController.addUserScript(
            WKUserScript(source: HTMLPreview.guardScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }

    private static let unwantedFeatures: Set<String> = [
        "LinkPreconnect", "LinkPreconnectEarlyHintsEnabled", "LinkPrefetchEnabled", "SpeculationRulesPrefetchEnabled",
        "ServiceWorkersEnabled", "SharedWorkerEnabled", "WebTransportEnabled", "NotificationsEnabled", "ScreenWakeLockAPIEnabled",
        "WebShareFileAPIEnabled", "GamepadVibrationActuatorEnabled",
    ]

    private static func disableFeatures(of preferences: WKPreferences) {
        let classObject: AnyObject = WKPreferences.self
        let all = NSSelectorFromString("_features")
        let set = NSSelectorFromString("_setEnabled:forFeature:")
        guard classObject.responds(to: all), preferences.responds(to: set),
            let features = classObject.perform(all)?.takeUnretainedValue() as? [NSObject]
        else { return }
        typealias SetEnabled = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let call = unsafeBitCast(preferences.method(for: set), to: SetEnabled.self)
        for feature in features {
            guard feature.responds(to: NSSelectorFromString("key")), let key = feature.value(forKey: "key") as? String else { continue }
            if unwantedFeatures.contains(key) { call(preferences, set, false, feature) }
        }
    }

    /// No sound from this page, whatever it finds to make one with.
    static func mute(_ webView: WKWebView) {
        let selector = NSSelectorFromString("_setPageMuted:")
        guard webView.responds(to: selector) else { return }
        typealias SetMuted = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(webView.method(for: selector), to: SetMuted.self)(webView, selector, 7)  // audio, capture, screen capture
    }

    /// The process the page runs in; 0 when there is none (or WebKit no longer says).
    static func processIdentifier(of webView: WKWebView) -> pid_t {
        guard webView.responds(to: NSSelectorFromString("_webProcessIdentifier")) else { return 0 }
        return (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
    }

    /// End the page's process. Letting go of the web view is not enough: a script that loops keeps its process spinning at a full
    /// core long after the view is gone (measured). Each preview has its own data store, so its own process: nothing else runs in it.
    /// Call it after the delegates are taken away.
    static func end(_ webView: WKWebView) {
        let selector = NSSelectorFromString("_killWebContentProcessAndResetState")
        if webView.responds(to: selector) {
            webView.perform(selector)
        } else {
            let pid = processIdentifier(of: webView)
            if pid > 0 { kill(pid, SIGKILL) }
        }
    }
}
