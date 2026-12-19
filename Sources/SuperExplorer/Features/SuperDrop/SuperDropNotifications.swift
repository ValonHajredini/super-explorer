import AppKit
import Observation
import SuperExplorerCore

// NB3 — the question on the other computer finds the person where they are: a system notification with Accept and Decline, answered
// without Super Explorer coming forward. The words and rules are Core's (`SuperDropQuestion.swift`); the system's own center is behind
// the `SuperDropNotifier` seam (`SuperDropSystemNotifier.swift`), so a test never posts to the real Notification Center.
//
// Two places only, for NB3b's login helper as much as for this app:
//   • where a question is PRESENTED — `SuperDropQuestionPresenter.questionsDidChange(open:)`, called by `SuperDropExchanges` whenever the
//     list of questions that wait for an answer changes (this class is the one presenter: it posts what is new, takes away what is not
//     open any more, and sets the Dock badge);
//   • where an answer is RESOLVED — `SuperDropExchanges.answer(transferID:peer:_:via:)`: the first answer wins, from wherever it comes.

/// What a notification says about one question that waits for an answer.
struct SuperDropQuestionInfo: Equatable, Sendable {
    var transferID: String
    var peer: String
    /// The sender's name as one plain line of at most 60 characters (`SuperDropNotificationText.oneLine`).
    var sender: String
    var fileName: String
    var size: Int64
}

/// Somebody who shows the open questions to the person (a notification, a menu bar helper…).
@MainActor
protocol SuperDropQuestionPresenter: AnyObject {
    /// The questions that wait for an answer now, oldest first. Called on every change; what is new is shown, what is gone is taken away.
    func questionsDidChange(open: [SuperDropQuestionInfo])
}

// MARK: the system's notifications, behind a seam

/// One line of a notification's category: what the person can press.
struct SuperDropNotificationAction: Equatable, Sendable {
    var id: String
    var title: String
}

enum SuperDropNotificationCategory {
    /// "“Maya’s MacBook Pro” wants to send you a file" — Accept / Decline.
    static let question = "superdrop.question"
    /// "Report.pdf arrived from “Maya’s MacBook Pro”" — Show.
    static let received = "superdrop.received"
    /// "Report.pdf from “Maya’s MacBook Pro” could not be saved" — nothing to press.
    static let failed = "superdrop.failed"

    static let accept = "accept"
    static let decline = "decline"
    static let show = "show"

    static func actions(of category: String) -> [SuperDropNotificationAction] {
        switch category {
        case question:
            [
                SuperDropNotificationAction(id: accept, title: String(localized: "Accept")),
                SuperDropNotificationAction(id: decline, title: String(localized: "Decline")),
            ]
        case received: [SuperDropNotificationAction(id: show, title: String(localized: "Show"))]
        default: []
        }
    }
}

/// What is posted. No picture, no attachment, no preview of the file: the sender is not trusted yet (NB7 adds previews from computers that are).
struct SuperDropNotificationContent: Equatable, Sendable {
    var id: String
    var category: String
    /// Notifications of one sender are stacked (the sender's ID).
    var thread: String
    var title: String
    var body: String
    var userInfo: [String: String]
    /// The default sound, for a question only.
    var sound: Bool
}

@MainActor
protocol SuperDropNotifier: AnyObject {
    /// False: this build cannot use the system's notifications (a bare `swift run` binary has no bundle); the map offers nothing then.
    var isAvailable: Bool { get }
    func authorization() async -> SuperDropNotificationAuthorization
    /// The system's own question — only ever called by the person's press of "Allow Notifications".
    func requestAuthorization() async -> SuperDropNotificationAuthorization
    func post(_ content: SuperDropNotificationContent)
    /// Takes the notifications off the screen and out of the queue.
    func remove(ids: [String])
}

/// Where nothing can be posted (an unbundled binary).
@MainActor
final class SuperDropNoNotifier: SuperDropNotifier {
    var isAvailable: Bool { false }
    func authorization() async -> SuperDropNotificationAuthorization { .denied }
    func requestAuthorization() async -> SuperDropNotificationAuthorization { .denied }
    func post(_ content: SuperDropNotificationContent) {}
    func remove(ids: [String]) {}
}

/// The stand-in under `SE_E2E=1`: what the system's center would have been told, kept for the test state. Never posts anything.
@MainActor
final class SuperDropFakeNotifier: SuperDropNotifier {
    private(set) var current: SuperDropNotificationAuthorization
    /// Delivered and not taken away.
    private(set) var delivered: [SuperDropNotificationContent] = []
    /// Everything that was ever delivered, oldest first (a test can press an action of a notification that is gone: a late tap).
    private(set) var history: [SuperDropNotificationContent] = []
    private(set) var removed: [String] = []
    private(set) var requests = 0

    init(authorization: SuperDropNotificationAuthorization) { current = authorization }

    var isAvailable: Bool { true }
    func authorization() async -> SuperDropNotificationAuthorization { current }
    func requestAuthorization() async -> SuperDropNotificationAuthorization {
        requests += 1
        if current == .notDetermined { current = .allowed }
        return current
    }

    func post(_ content: SuperDropNotificationContent) {
        // the system delivers nothing to an app that is not allowed
        guard current == .allowed else { return }
        delivered.removeAll { $0.id == content.id }
        delivered.append(content)
        history.append(content)
    }

    func remove(ids: [String]) {
        removed.append(contentsOf: ids)
        delivered.removeAll { ids.contains($0.id) }
    }
}

// MARK: what a press in a notification says

/// An answer or a tap, as the system's center hands it to the delegate (or a test hands it to the same place).
struct SuperDropNotificationResponse: Equatable, Sendable {
    enum Action: Equatable, Sendable { case accept, decline, show, tap }
    var action: Action
    var category: String
    var transferID: String?
    var peer: String?
    /// The saved file's path (a "received" notification).
    var path: String?
}

// MARK: the model

@MainActor
@Observable
final class SuperDropNotifications: SuperDropQuestionPresenter {
    static let shared = SuperDropNotifications()

    private(set) var authorization = SuperDropNotificationAuthorization.notDetermined
    private(set) var isAvailable = false
    private(set) var lineDismissed = false
    /// What the Dock icon's badge says (empty = none).
    private(set) var badge = ""
    /// A test made the app believe it is in the background.
    private(set) var pretendsInactive = false
    /// How often "Open Notification Settings" was pressed (under e2e nothing is opened).
    private(set) var settingsOpened = 0
    @ObservationIgnored private(set) var notifier: any SuperDropNotifier = SuperDropNoNotifier()
    @ObservationIgnored private var posted: [String: SuperDropQuestionInfo] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var shownFiles: [String] = []

    private init() {}

    /// The line under the map about notifications.
    var line: SuperDropNotificationRules.Line {
        isAvailable ? SuperDropNotificationRules.line(authorization: authorization, dismissed: lineDismissed) : .none
    }

    // MARK: start

    /// At launch (before the first window): the delegate is set so an action that arrives early is not lost, the categories are made, and
    /// what an earlier run left in Notification Center (questions nobody can answer any more) is taken away.
    func start() {
        guard !started else { return }
        started = true
        let environment = AppServices.shared.environment
        lineDismissed = AppServices.shared.settings.get("superdrop", as: SuperDropSettings.self, fallback: SuperDropSettings()).notificationsLineDismissed
        if environment.isE2E {
            notifier = SuperDropFakeNotifier(authorization: environment.superDropNotifications ?? .allowed)
        } else if SuperDropSystemNotifier.isUsable {
            notifier = SuperDropSystemNotifier()
        }
        isAvailable = notifier.isAvailable
        SuperDropExchanges.shared.presenters.append(self)
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SuperDropNotifications.shared.refreshAuthorization() }
        }
        // the questions of this run cannot be answered by the notification any more once the app is gone
        center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SuperDropNotifications.shared.retireAll() }
        }
        refreshAuthorization()
    }

    func refreshAuthorization() {
        Task { [weak self] in
            guard let self else { return }
            let now = await notifier.authorization()
            if now != authorization { authorization = now }
        }
    }

    // MARK: the person's choices about notifications

    /// "Allow Notifications": the system's question, asked now and never before.
    func requestPermission() {
        Task { [weak self] in
            guard let self else { return }
            authorization = await notifier.requestAuthorization()
        }
    }

    /// "Open Notification Settings": System Settings ▸ Notifications. A fixed address, never built from anything. Recorded, not opened, under e2e.
    func openSettings() {
        settingsOpened += 1
        guard !AppServices.shared.environment.isE2E else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    func dismissLine() {
        lineDismissed = true
        var settings = AppServices.shared.settings.get("superdrop", as: SuperDropSettings.self, fallback: SuperDropSettings())
        settings.notificationsLineDismissed = true
        try? AppServices.shared.settings.set("superdrop", settings)
    }

    // MARK: presenting a question

    func questionsDidChange(open: [SuperDropQuestionInfo]) {
        let ids = Set(open.map(\.transferID))
        for question in open where posted[question.transferID] == nil {
            posted[question.transferID] = question
            notifier.post(Self.content(for: question))
        }
        let gone = posted.keys.filter { !ids.contains($0) }
        if !gone.isEmpty {
            gone.forEach { posted[$0] = nil }
            notifier.remove(ids: gone)
        }
        let label = SuperDropNotificationRules.badge(openQuestions: open.count)
        if label != badge {
            badge = label
            NSApp.dockTile.badgeLabel = label.isEmpty ? nil : label
        }
    }

    private func retireAll() {
        notifier.remove(ids: Array(posted.keys))
        posted.removeAll()
        NSApp.dockTile.badgeLabel = nil
    }

    static func content(for question: SuperDropQuestionInfo) -> SuperDropNotificationContent {
        SuperDropNotificationContent(
            id: question.transferID, category: SuperDropNotificationCategory.question, thread: question.peer,
            title: String(localized: "“\(question.sender)” wants to send you a file"),
            body: SuperDropQuestionCard.detail(name: question.fileName, size: question.size),
            userInfo: ["transferID": question.transferID, "peer": question.peer], sound: true)
    }

    // MARK: what happened to a file after the answer

    enum Outcome {
        case received(file: URL, name: String, sender: String, peer: String)
        case notSaved(name: String, sender: String, peer: String, reason: String)
        case cancelled(name: String, sender: String, peer: String)
    }

    /// A second notification — only for a person who did not see it happen (the app is in the background, or has no window to show the row in).
    func announce(_ outcome: Outcome, transferID: String) {
        guard SuperDropNotificationRules.notifyOutcome(appIsActive: appIsActive, hasWindow: hasWindow) else { return }
        switch outcome {
        case .received(let file, let name, let sender, let peer):
            notifier.post(
                SuperDropNotificationContent(
                    id: "arrived.\(transferID)", category: SuperDropNotificationCategory.received, thread: peer,
                    title: String(localized: "\(name) arrived from “\(sender)”"), body: String(localized: "Saved in Downloads"),
                    userInfo: ["path": file.path, "peer": peer], sound: false))
        case .notSaved(let name, let sender, let peer, let reason):
            notifier.post(
                SuperDropNotificationContent(
                    id: "failed.\(transferID)", category: SuperDropNotificationCategory.failed, thread: peer,
                    title: String(localized: "\(name) from “\(sender)” could not be saved"), body: reason, userInfo: ["peer": peer], sound: false))
        case .cancelled(let name, let sender, let peer):
            notifier.post(
                SuperDropNotificationContent(
                    id: "failed.\(transferID)", category: SuperDropNotificationCategory.failed, thread: peer,
                    title: String(localized: "“\(sender)” cancelled sending \(name)"), body: String(localized: "Nothing was saved."),
                    userInfo: ["peer": peer], sound: false))
        }
    }

    var appIsActive: Bool { NSApp.isActive && !pretendsInactive }
    var hasWindow: Bool { !AppServices.shared.windows.tabGroups.isEmpty }

    // MARK: pressed in a notification (the delegate calls this; so does a test)

    /// The one entry for everything the person does in a notification. An answer goes to the same resolver as the card's: the first wins.
    func handle(_ response: SuperDropNotificationResponse) {
        switch response.action {
        case .accept, .decline:
            guard let id = response.transferID else { return }
            let answered = SuperDropExchanges.shared.answer(
                transferID: id, peer: response.peer, response.action == .accept ? .accept : .decline, via: .notification)
            // a notification whose question is gone (answered in the app, timed out) has nothing left to say: off the screen
            if !answered { notifier.remove(ids: [id]) }
        case .show:
            show(file: response.path)
        case .tap:
            if response.category == SuperDropNotificationCategory.received {
                show(file: response.path)
            } else {
                showMap()
            }
        }
    }

    /// A tap on a question: the map, where the card is. A window is opened when there is none.
    private func showMap() {
        if !AppServices.shared.environment.isE2E { NSApp.activate() }
        SuperDropActions.open(in: AppServices.shared.windows.focused?.context)
    }

    /// "Show": a window on the folder with the file selected.
    private func show(file path: String?) {
        guard let path else { return }
        let url = URL(fileURLWithPath: path)
        shownFiles.append(path)
        if !AppServices.shared.environment.isE2E { NSApp.activate() }
        WindowManager.openWindow(at: url.deletingLastPathComponent(), from: AppServices.shared.windows.focused, select: [url])
    }

    /// `willPresent`: the app is in front. A banner only when the question is not already in front of the person.
    func showsBannerWhileActive(category: String) -> Bool {
        guard category == SuperDropNotificationCategory.question else { return true }
        return SuperDropNotificationRules.showBanner(cardIsVisible: cardIsVisible)
    }

    /// Does a window the person can see show the question's card: the map, or the transfers popover?
    var cardIsVisible: Bool {
        if TransferPopover.existing?.isShown == true { return true }
        let windows = AppServices.shared.windows
        for group in windows.tabGroups {
            let tab = windows.selectedTab(of: group[0])
            guard let window = tab.window, window.isVisible, !window.isMiniaturized else { continue }
            if tab.context.model.activePane.isSuperDrop { return true }
        }
        return false
    }

    // MARK: tests

    func pretendActive(_ active: Bool) { pretendsInactive = !active }

    var fake: SuperDropFakeNotifier? { notifier as? SuperDropFakeNotifier }

    /// The newest notification of `category` that was ever delivered (a test presses its actions, also when it is gone).
    func newest(category: String) -> SuperDropNotificationContent? { fake?.history.last { $0.category == category } }

    /// What a press of `action` on `content` sends to `handle` — what the delegate builds from the system's response.
    func response(_ action: SuperDropNotificationResponse.Action, on content: SuperDropNotificationContent) -> SuperDropNotificationResponse {
        SuperDropNotificationResponse(
            action: action, category: content.category, transferID: content.userInfo["transferID"], peer: content.userInfo["peer"],
            path: content.userInfo["path"])
    }

    var testState: [String: Any] {
        let fake = fake
        func describe(_ content: SuperDropNotificationContent) -> [String: Any] {
            [
                "id": content.id, "category": content.category, "thread": content.thread, "title": content.title, "body": content.body,
                "actions": SuperDropNotificationCategory.actions(of: content.category).map { ["id": $0.id, "title": $0.title] },
                // nothing but words: no picture, no attachment, the default sound for a question and none for the rest
                "attachments": 0, "hasImage": false, "sound": content.sound, "interruption": "active",
            ]
        }
        return [
            "authorization": authorization.rawValue, "available": isAvailable, "delivered": (fake?.delivered ?? []).map(describe),
            "removed": fake?.removed ?? [], "badge": badge, "lineShown": line != .none, "lineKind": line.rawValue,
            "lineDismissed": lineDismissed, "requests": fake?.requests ?? 0, "settingsOpened": settingsOpened,
            "answers": SuperDropExchanges.shared.answerLog.map { ["transferID": $0.transferID, "via": $0.via, "outcome": $0.outcome] },
            "appActive": appIsActive, "shown": shownFiles, "dockBadge": NSApp.dockTile.badgeLabel ?? "",
        ]
    }
}
