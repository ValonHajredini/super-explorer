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
            notifier = SuperDropSystemNotifier(
                onResponse: { SuperDropNotifications.shared.handle($0) },
                showsBanner: { SuperDropNotifications.shared.showsBannerWhileActive(category: $0) })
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

    // MARK: "Receiving 3 items from OFFICE-PC" (NB9, §16.7)

    /// What "Accept without asking" says instead of a question. Taken away when the transfer ends or is paused.
    func announceReceiving(_ model: SuperDropIncoming) {
        let id = "receiving.\(model.transferID)"
        guard !receivingPosted.contains(id) else { return }
        receivingPosted.insert(id)
        notifier.post(
            .receiving(
                sender: SuperDropNotificationText.oneLine(model.from.name).isEmpty ? SuperDropName.fallback(for: model.from.id) : SuperDropNotificationText.oneLine(model.from.name),
                peer: model.from.id.string, transferID: model.transferID, what: SuperDropOfferText.what(model.offer),
                detail: SuperDropNotificationText.detail(name: SuperDropOfferText.nameList(model.offer), size: model.offer.size)))
    }

    func endReceiving(transferID: String, paused: Bool) {
        let id = "receiving.\(transferID)"
        guard receivingPosted.remove(id) != nil else { return }
        notifier.remove(ids: [id])
    }

    @ObservationIgnored private var receivingPosted = Set<String>()

    private func retireAll() {
        notifier.remove(ids: Array(posted.keys))
        posted.removeAll()
        NSApp.dockTile.badgeLabel = nil
    }

    static func content(for question: SuperDropQuestionInfo) -> SuperDropNotificationContent { .question(question) }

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
            notifier.post(.arrived(file: file, name: name, sender: sender, peer: peer, transferID: transferID))
        case .notSaved(let name, let sender, let peer, let reason):
            notifier.post(.notSaved(name: name, sender: sender, peer: peer, reason: reason, transferID: transferID))
        case .cancelled(let name, let sender, let peer):
            notifier.post(.cancelled(name: name, sender: sender, peer: peer, transferID: transferID))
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
            // NB14: a Wi-Fi share's Join / Not Now is the second press of the code comparison, never an answer to a file question
            if response.category == SuperDropNotificationCategory.wifi {
                if let session = SuperDropShareCenter.shared.session(id: id) {
                    session.press(response.action == .accept)
                } else {
                    notifier.remove(ids: [id])
                }
                return
            }
            let answered = SuperDropExchanges.shared.answer(
                transferID: id, peer: response.peer, response.action == .accept ? .accept : .decline, via: .notification)
            // a notification whose question is gone (answered in the app, timed out) has nothing left to say: off the screen
            if !answered { notifier.remove(ids: [id]) }
        case .cancel:
            if let id = response.transferID { SuperDropExchanges.shared.cancelReceiving(transferID: id, peer: response.peer) }
            if let id = response.transferID { notifier.remove(ids: ["receiving.\(id)"]) }
        case .show:
            if response.category == SuperDropNotificationCategory.receiving { showMap() } else { show(file: response.path) }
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
        SuperDropNotificationResponse(action, on: content)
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
