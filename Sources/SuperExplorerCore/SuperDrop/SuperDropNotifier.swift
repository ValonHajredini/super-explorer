import Foundation
import UserNotifications

// NB3 — the question on the other computer finds the person where they are: a system notification with Accept and Decline, answered
// without Super Explorer coming forward. NB3b moved the pieces both the app and its login helper need here: the words of a notification, the
// seam in front of the system's center (`SuperDropNotifier`), the stand-in a test uses and the system's own notifier with its delegate. The
// model that decides WHEN to post (the app's `SuperDropNotifications`, the helper's `HelperQuestions`) stays with each of them.

/// What a notification says about one question that waits for an answer.
public struct SuperDropQuestionInfo: Equatable, Sendable {
    public var transferID: String
    public var peer: String
    /// The sender's name as one plain line of at most 60 characters (`SuperDropNotificationText.oneLine`).
    public var sender: String
    /// What the second line shows: the name of one file, or the top-level names of a transfer of several items.
    public var fileName: String
    public var size: Int64
    /// What the title says is coming: "a file" or "1,000 items" (`SuperDropOfferText.what`).
    public var what: String
    /// NB7 (§14): the code to compare ("482 913"), when the pairing has one; empty = none.
    public var code: String
    /// NB7: the sender is a computer the person trusts (the check).
    public var trusted: Bool
    /// NB7 (§14.9): the name of the trusted computer this one is dressed as; empty = nobody.
    public var lookalike: String

    public init(
        transferID: String, peer: String, sender: String, fileName: String, size: Int64, what: String = String(localized: "a file"),
        code: String = "", trusted: Bool = false, lookalike: String = ""
    ) {
        self.code = code
        self.trusted = trusted
        self.lookalike = lookalike
        self.transferID = transferID
        self.peer = peer
        self.sender = sender
        self.fileName = fileName
        self.size = size
        self.what = what
    }

    /// The question of an offer, as the notification and the helper show it.
    public init(transferID: String, peer: String, sender: String, offer: SuperDropOffer, code: String = "", trusted: Bool = false, lookalike: String = "") {
        self.init(
            transferID: transferID, peer: peer, sender: sender, fileName: SuperDropOfferText.nameList(offer), size: offer.size,
            what: SuperDropOfferText.what(offer), code: code, trusted: trusted, lookalike: lookalike)
    }
}

/// Somebody who shows the open questions to the person (a notification, a menu bar helper…).
@MainActor
public protocol SuperDropQuestionPresenter: AnyObject {
    /// The questions that wait for an answer now, oldest first. Called on every change; what is new is shown, what is gone is taken away.
    func questionsDidChange(open: [SuperDropQuestionInfo])
}

/// One line of a notification's category: what the person can press.
public struct SuperDropNotificationAction: Equatable, Sendable {
    public var id: String
    public var title: String
    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public enum SuperDropNotificationCategory {
    /// "“Maya’s MacBook Pro” wants to send you a file" — Accept / Decline.
    public static let question = "superdrop.question"
    /// "Report.pdf arrived from “Maya’s MacBook Pro”" — Show.
    public static let received = "superdrop.received"
    /// "Report.pdf from “Maya’s MacBook Pro” could not be saved" — nothing to press.
    public static let failed = "superdrop.failed"
    /// NB9 (§16.7): "Receiving 3 items from “OFFICE-PC”" — Show / Cancel. Posted for a transfer that "Accept without asking" took in.
    public static let receiving = "superdrop.receiving"
    /// NB14 (§21.7): "“Maya’s MacBook Pro” wants to share the Wi-Fi “Home”" — Join / Not Now. The code is in the body, never the password (it has not been sent).
    public static let wifi = "superdrop.wifi"

    public static let accept = "accept"
    public static let decline = "decline"
    public static let show = "show"
    public static let cancel = "cancel"

    public static func actions(of category: String) -> [SuperDropNotificationAction] {
        switch category {
        case question:
            [
                SuperDropNotificationAction(id: accept, title: String(localized: "Accept")),
                SuperDropNotificationAction(id: decline, title: String(localized: "Decline")),
            ]
        case received: [SuperDropNotificationAction(id: show, title: String(localized: "Show"))]
        case receiving:
            [
                SuperDropNotificationAction(id: show, title: String(localized: "Show")),
                SuperDropNotificationAction(id: cancel, title: String(localized: "Cancel")),
            ]
        case wifi:
            [
                SuperDropNotificationAction(id: accept, title: String(localized: "Join")),
                SuperDropNotificationAction(id: decline, title: String(localized: "Not Now")),
            ]
        default: []
        }
    }
}

/// What is posted. No picture, no attachment, no preview of the file: the sender is not trusted yet (NB7 adds previews from computers that are).
public struct SuperDropNotificationContent: Equatable, Sendable {
    public var id: String
    public var category: String
    /// Notifications of one sender are stacked (the sender's ID).
    public var thread: String
    public var title: String
    public var body: String
    public var userInfo: [String: String]
    /// The default sound, for a question only.
    public var sound: Bool

    public init(id: String, category: String, thread: String, title: String, body: String, userInfo: [String: String], sound: Bool) {
        self.id = id
        self.category = category
        self.thread = thread
        self.title = title
        self.body = body
        self.userInfo = userInfo
        self.sound = sound
    }

    /// "“sender” wants to send you a file" — Accept / Decline.
    public static func question(_ question: SuperDropQuestionInfo) -> SuperDropNotificationContent {
        SuperDropNotificationContent(
            id: question.transferID, category: SuperDropNotificationCategory.question, thread: question.peer,
            title: String(localized: "“\(question.sender)” wants to send you \(question.what)"),
            body: ([SuperDropNotificationText.detail(name: question.fileName, size: question.size)] + SuperDropTrustText.notificationLines(question))
                .joined(separator: "\n"),
            userInfo: ["transferID": question.transferID, "peer": question.peer], sound: true)
    }

    /// "Report.pdf arrived from “sender”" — Show. `name` is the name the file was saved under (a taken name is numbered).
    public static func arrived(file: URL, name: String, sender: String, peer: String, transferID: String) -> SuperDropNotificationContent {
        SuperDropNotificationContent(
            id: "arrived.\(transferID)", category: SuperDropNotificationCategory.received, thread: peer,
            title: String(localized: "\(name) arrived from “\(sender)”"), body: String(localized: "Saved in Downloads"),
            userInfo: ["path": file.path, "peer": peer], sound: false)
    }

    /// NB9 (§16.7): "Receiving 3 items from “OFFICE-PC”" — what "Accept without asking" says instead of a question. `what` is `SuperDropOfferText.what` ("a file", "3 items").
    public static func receiving(sender: String, peer: String, transferID: String, what: String, detail: String) -> SuperDropNotificationContent {
        SuperDropNotificationContent(
            id: "receiving.\(transferID)", category: SuperDropNotificationCategory.receiving, thread: peer,
            title: String(localized: "Receiving \(what) from “\(sender)”"), body: detail,
            userInfo: ["transferID": transferID, "peer": peer], sound: false)
    }

    /// NB14 (§21.7): the question on the computer that is asked to join. Words only: the name of the network and the code; no password exists on this side yet.
    public static func wifiShare(id: String, sharer: String, peer: String, ssid: String, code: String) -> SuperDropNotificationContent {
        SuperDropNotificationContent(
            id: id, category: SuperDropNotificationCategory.wifi, thread: peer,
            title: String(localized: "“\(sharer)” wants to share the Wi-Fi “\(ssid)”"),
            body: String(localized: "Code \(code)"), userInfo: ["transferID": id, "peer": peer], sound: true)
    }

    public static func notSaved(name: String, sender: String, peer: String, reason: String, transferID: String) -> SuperDropNotificationContent {
        SuperDropNotificationContent(
            id: "failed.\(transferID)", category: SuperDropNotificationCategory.failed, thread: peer,
            title: String(localized: "\(name) from “\(sender)” could not be saved"), body: reason, userInfo: ["peer": peer], sound: false)
    }

    public static func cancelled(name: String, sender: String, peer: String, transferID: String) -> SuperDropNotificationContent {
        SuperDropNotificationContent(
            id: "failed.\(transferID)", category: SuperDropNotificationCategory.failed, thread: peer,
            title: String(localized: "“\(sender)” cancelled sending \(name)"), body: String(localized: "Nothing was saved."),
            userInfo: ["peer": peer], sound: false)
    }
}

extension SuperDropNotificationText {
    /// "Report.pdf · 2.4 MB"
    public static func detail(name: String, size: Int64) -> String {
        name + " · " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

@MainActor
public protocol SuperDropNotifier: AnyObject {
    /// False: this build cannot use the system's notifications (a bare `swift run` binary has no bundle); the map offers nothing then.
    var isAvailable: Bool { get }
    func authorization() async -> SuperDropNotificationAuthorization
    /// The system's own question — only ever called by the person's press of "Allow Notifications" (or, NB3b, by the helper right after
    /// the person turned "Receive when closed" on).
    func requestAuthorization() async -> SuperDropNotificationAuthorization
    func post(_ content: SuperDropNotificationContent)
    /// Takes the notifications off the screen and out of the queue.
    func remove(ids: [String])
}

/// Where nothing can be posted (an unbundled binary).
@MainActor
public final class SuperDropNoNotifier: SuperDropNotifier {
    public init() {}
    public var isAvailable: Bool { false }
    public func authorization() async -> SuperDropNotificationAuthorization { .denied }
    public func requestAuthorization() async -> SuperDropNotificationAuthorization { .denied }
    public func post(_ content: SuperDropNotificationContent) {}
    public func remove(ids: [String]) {}
}

/// The stand-in under `SE_E2E=1`: what the system's center would have been told, kept for the test state. Never posts anything.
@MainActor
public final class SuperDropFakeNotifier: SuperDropNotifier {
    public private(set) var current: SuperDropNotificationAuthorization
    /// Delivered and not taken away.
    public private(set) var delivered: [SuperDropNotificationContent] = []
    /// Everything that was ever delivered, oldest first (a test can press an action of a notification that is gone: a late tap).
    public private(set) var history: [SuperDropNotificationContent] = []
    public private(set) var removed: [String] = []
    public private(set) var requests = 0

    public init(authorization: SuperDropNotificationAuthorization) { current = authorization }

    public var isAvailable: Bool { true }
    public func authorization() async -> SuperDropNotificationAuthorization { current }
    public func requestAuthorization() async -> SuperDropNotificationAuthorization {
        requests += 1
        if current == .notDetermined { current = .allowed }
        return current
    }

    public func post(_ content: SuperDropNotificationContent) {
        // the system delivers nothing to an app that is not allowed
        guard current == .allowed else { return }
        delivered.removeAll { $0.id == content.id }
        delivered.append(content)
        history.append(content)
    }

    public func remove(ids: [String]) {
        removed.append(contentsOf: ids)
        delivered.removeAll { ids.contains($0.id) }
    }
}

/// An answer or a tap, as the system's center hands it to the delegate (or a test hands it to the same place).
public struct SuperDropNotificationResponse: Equatable, Sendable {
    public enum Action: Equatable, Sendable { case accept, decline, show, tap, cancel }
    public var action: Action
    public var category: String
    public var transferID: String?
    public var peer: String?
    /// The saved file's path (a "received" notification).
    public var path: String?

    public init(action: Action, category: String, transferID: String? = nil, peer: String? = nil, path: String? = nil) {
        self.action = action
        self.category = category
        self.transferID = transferID
        self.peer = peer
        self.path = path
    }

    /// What a press of `action` on `content` sends — what the delegate builds from the system's response.
    public init(_ action: Action, on content: SuperDropNotificationContent) {
        self.init(
            action: action, category: content.category, transferID: content.userInfo["transferID"], peer: content.userInfo["peer"],
            path: content.userInfo["path"])
    }
}

// MARK: the system's own notifications

/// The system's own notifications (`UNUserNotificationCenter`), used by a program that is a real bundle. Never made under `SE_E2E=1`.
@MainActor
public final class SuperDropSystemNotifier: SuperDropNotifier {
    /// A bare executable (`swift run`) has no bundle and `UNUserNotificationCenter.current()` would trap in it.
    public static var isUsable: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    private let center = UNUserNotificationCenter.current()
    private let delegate: SuperDropNotificationDelegate

    /// `onResponse`: what the person pressed (called on the main actor). `showsBanner`: asked while the program is in front, with the category.
    public init(
        onResponse: @escaping @MainActor @Sendable (SuperDropNotificationResponse) -> Void,
        showsBanner: @escaping @MainActor @Sendable (String) -> Bool = { _ in true }
    ) {
        delegate = SuperDropNotificationDelegate(onResponse: onResponse, showsBanner: showsBanner)
        center.delegate = delegate
        center.setNotificationCategories([
            // Accept does not bring the program forward: the person answers where they are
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
            UNNotificationCategory(
                identifier: SuperDropNotificationCategory.receiving,
                actions: [
                    UNNotificationAction(identifier: SuperDropNotificationCategory.show, title: String(localized: "Show"), options: [.foreground]),
                    UNNotificationAction(identifier: SuperDropNotificationCategory.cancel, title: String(localized: "Cancel"), options: [.destructive]),
                ], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: SuperDropNotificationCategory.failed, actions: [], intentIdentifiers: [], options: []),
            UNNotificationCategory(
                identifier: SuperDropNotificationCategory.wifi,
                actions: [
                    UNNotificationAction(identifier: SuperDropNotificationCategory.accept, title: String(localized: "Join"), options: []),
                    UNNotificationAction(identifier: SuperDropNotificationCategory.decline, title: String(localized: "Not Now"), options: [.destructive]),
                ], intentIdentifiers: [], options: []),
        ])
        removeOldQuestions()
    }

    public var isAvailable: Bool { true }

    public func authorization() async -> SuperDropNotificationAuthorization {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        default: return .allowed  // authorized, provisional, ephemeral
        }
    }

    public func requestAuthorization() async -> SuperDropNotificationAuthorization {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await authorization()
    }

    public func post(_ content: SuperDropNotificationContent) {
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

    public func remove(ids: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// Questions an earlier run left in Notification Center cannot be answered any more: their lines are gone with the program.
    private func removeOldQuestions() {
        Task { [center] in
            let old = await center.deliveredNotifications()
                .filter { $0.request.content.categoryIdentifier == SuperDropNotificationCategory.question }
                .map(\.request.identifier)
            if !old.isEmpty { center.removeDeliveredNotifications(withIdentifiers: old) }
        }
    }
}

/// The system calls these from its own queue, so the class is `nonisolated` (a main-actor `@objc` thunk checks its executor and kills the
/// program off the main thread). Everything is turned into plain values first, then handed to the main actor.
nonisolated final class SuperDropNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    private let onResponse: @MainActor @Sendable (SuperDropNotificationResponse) -> Void
    private let showsBanner: @MainActor @Sendable (String) -> Bool

    init(
        onResponse: @escaping @MainActor @Sendable (SuperDropNotificationResponse) -> Void,
        showsBanner: @escaping @MainActor @Sendable (String) -> Bool
    ) {
        self.onResponse = onResponse
        self.showsBanner = showsBanner
    }

    /// A press on an action or on the notification itself.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        let action: SuperDropNotificationResponse.Action
        switch response.actionIdentifier {
        case SuperDropNotificationCategory.accept: action = .accept
        case SuperDropNotificationCategory.decline: action = .decline
        case SuperDropNotificationCategory.show: action = .show
        case SuperDropNotificationCategory.cancel: action = .cancel
        case UNNotificationDefaultActionIdentifier: action = .tap
        default: return  // dismissed: the question stays where it is
        }
        let info = content.userInfo
        let parsed = SuperDropNotificationResponse(
            action: action, category: content.categoryIdentifier, transferID: info["transferID"] as? String, peer: info["peer"] as? String,
            path: info["path"] as? String)
        let handler = onResponse
        await MainActor.run { handler(parsed) }
    }

    /// The program is in front: a banner, unless the question's card is already in front of the person.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let category = notification.request.content.categoryIdentifier
        let ask = showsBanner
        let banner = await MainActor.run { ask(category) }
        return banner ? [.banner, .list, .sound] : []
    }
}
