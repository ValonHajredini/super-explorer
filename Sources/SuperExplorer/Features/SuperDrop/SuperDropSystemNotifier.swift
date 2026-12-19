import AppKit
import SuperExplorerCore
import UserNotifications

/// The system's own notifications (`UNUserNotificationCenter`), used by an app that is a real bundle. Never made under `SE_E2E=1`.
@MainActor
final class SuperDropSystemNotifier: SuperDropNotifier {
    /// A bare executable (`swift run`) has no bundle and `UNUserNotificationCenter.current()` would trap in it.
    static var isUsable: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    private let center = UNUserNotificationCenter.current()

    init() {
        center.delegate = SuperDropNotificationDelegate.shared
        center.setNotificationCategories([
            // Accept does not bring the app forward: the person answers where they are
            UNNotificationCategory(
                identifier: SuperDropNotificationCategory.question,
                actions: [
                    UNNotificationAction(identifier: SuperDropNotificationCategory.accept, title: String(localized: "Accept"), options: []),
                    UNNotificationAction(identifier: SuperDropNotificationCategory.decline, title: String(localized: "Decline"), options: [.destructive]),
                ], intentIdentifiers: [], options: []),
            UNNotificationCategory(
                identifier: SuperDropNotificationCategory.received,
                actions: [UNNotificationAction(identifier: SuperDropNotificationCategory.show, title: String(localized: "Show"), options: [.foreground])],
                intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: SuperDropNotificationCategory.failed, actions: [], intentIdentifiers: [], options: []),
        ])
        removeOldQuestions()
    }

    var isAvailable: Bool { true }

    func authorization() async -> SuperDropNotificationAuthorization {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        default: return .allowed  // authorized, provisional, ephemeral
        }
    }

    func requestAuthorization() async -> SuperDropNotificationAuthorization {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await authorization()
    }

    func post(_ content: SuperDropNotificationContent) {
        let message = UNMutableNotificationContent()
        message.title = content.title
        message.body = content.body
        message.categoryIdentifier = content.category
        message.threadIdentifier = content.thread
        message.userInfo = content.userInfo
        if content.sound { message.sound = .default }
        message.interruptionLevel = .active  // time-sensitive would need an entitlement
        center.add(UNNotificationRequest(identifier: content.id, content: message, trigger: nil)) { _ in }
    }

    func remove(ids: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// Questions an earlier run left in Notification Center cannot be answered any more: their lines are gone with the app.
    private func removeOldQuestions() {
        Task { [center] in
            let old = await center.deliveredNotifications()
                .filter { $0.request.content.categoryIdentifier == SuperDropNotificationCategory.question }
                .map(\.request.identifier)
            if !old.isEmpty { center.removeDeliveredNotifications(withIdentifiers: old) }
        }
    }
}

/// The system calls these from its own queue, so the class is `nonisolated` (a main-actor `@objc` thunk checks its executor and kills the app off the main thread). Everything is turned into plain values first, then handed to the main actor.
nonisolated final class SuperDropNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = SuperDropNotificationDelegate()

    /// A press on an action or on the notification itself.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        let action: SuperDropNotificationResponse.Action
        switch response.actionIdentifier {
        case SuperDropNotificationCategory.accept: action = .accept
        case SuperDropNotificationCategory.decline: action = .decline
        case SuperDropNotificationCategory.show: action = .show
        case UNNotificationDefaultActionIdentifier: action = .tap
        default: return  // dismissed: the question stays in the app
        }
        let info = content.userInfo
        let parsed = SuperDropNotificationResponse(
            action: action, category: content.categoryIdentifier, transferID: info["transferID"] as? String, peer: info["peer"] as? String,
            path: info["path"] as? String)
        await MainActor.run { SuperDropNotifications.shared.handle(parsed) }
    }

    /// The app is in front: a banner, unless the question's card is already in front of the person.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let category = notification.request.content.categoryIdentifier
        let banner = await MainActor.run { SuperDropNotifications.shared.showsBannerWhileActive(category: category) }
        return banner ? [.banner, .list, .sound] : []
    }
}
