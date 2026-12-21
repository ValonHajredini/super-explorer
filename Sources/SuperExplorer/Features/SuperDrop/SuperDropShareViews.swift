import AppKit
import Observation
import SuperExplorerCore
import SwiftUI

// NB14 (rule book §21.2, §21.6): the sheet the sharer fills in before anything travels, and the card both people read while they compare the code.

// MARK: the sheet's model

/// What the sharer types and chooses. **The password lives here only until Share is pressed** and is wiped (overwritten, then emptied) when the sheet ends.
@MainActor
@Observable
final class SuperDropShareDraft {
    enum Stage: String { case intro, form }
    enum SecurityChoice: String, CaseIterable { case personal, open }

    let peer: SuperDropPerson
    private(set) var stage = Stage.form
    var ssid = ""
    var password = ""
    var security = SecurityChoice.personal
    var remember = false
    var portal = false
    /// The kind of the network this Mac is on, when macOS said (nil = not told).
    private(set) var detected: SuperDropWifiKind?
    private(set) var problem: String?
    private(set) var askedLocation = false
    private(set) var rememberedFound = false
    @ObservationIgnored var close: (() -> Void)?

    private var center: SuperDropShareCenter { SuperDropShareCenter.shared }

    init(peer: SuperDropPerson) { self.peer = peer }

    var keychainAvailable: Bool { center.keychain.isAvailable }

    /// What the sheet may do for the kind of network (`SuperDropShareRules.plan`).
    var plan: SuperDropShareRules.Plan { SuperDropShareRules.plan(for: detected ?? .unknown) }

    var refusal: String? {
        guard case .refuse(let kind) = plan else { return nil }
        return kind == .enterprise ? SuperDropShareText.enterprise : SuperDropShareText.unsupported
    }

    /// Chosen security: what the plan fixes, else what the person picked.
    var effectiveSecurity: SuperDropWifiSecurity {
        switch plan {
        case .share(let fixed): fixed
        default: security == .open ? .open : .personal
        }
    }

    var needsPassword: Bool { effectiveSecurity == .personal }

    func begin() {
        let platform = center.platform
        if platform.locationState == .notDetermined {
            stage = .intro  // one sentence first, the question only after Continue (§21.2)
        } else {
            readCurrent()
        }
    }

    /// "Continue": the one place the Location question can be raised.
    func continueToForm() {
        guard stage == .intro else { return }
        askedLocation = true
        Task { [weak self] in
            guard let self else { return }
            _ = await center.platform.requestLocation()
            readCurrent()
        }
    }

    /// "Type the name myself": no Location question at all.
    func skipLocation() { stage = .form }

    private func readCurrent() {
        stage = .form
        guard let current = center.platform.current() else { return }
        if let name = current.ssid, ssid.isEmpty { ssid = name }
        if let raw = current.security { detected = SuperDropWifiKind.classify(cwSecurity: raw) }
        if detected == .open { security = .open }
        ssidEdited()
    }

    /// The name changed: a saved password for it is offered back (only with the Keychain in use).
    func ssidEdited() {
        guard keychainAvailable, !ssid.isEmpty, password.isEmpty, let saved = center.keychain.load(ssid: ssid) else { return }
        password = saved.withText { $0 }
        saved.wipe()
        remember = true
        rememberedFound = true
    }

    func cancel() {
        wipe()
        close?()
    }

    func share() {
        problem = nil
        if let refusal { problem = refusal; return }
        let name = ssid.trimmingCharacters(in: .whitespaces)
        if let issue = SuperDropShareRules.ssidProblem(name) { problem = SuperDropShareText.ssidProblem(issue); return }
        let kind = effectiveSecurity
        if kind == .personal, let issue = SuperDropShareRules.passwordProblem(password) {
            problem = SuperDropShareText.passwordProblem(issue)
            return
        }
        let secret = SuperDropWifiSecret(kind == .personal ? password : "")
        if kind == .personal, keychainAvailable {
            if remember { center.keychain.save(ssid: name, secret: SuperDropWifiSecret(password)) } else { center.keychain.forget(ssid: name) }
        }
        let offer = SuperDropWifiOffer(ssid: name, security: kind, portal: portal)
        let peer = self.peer
        wipe()
        close?()
        center.start(sharing: offer, secret: secret, to: peer)
    }

    private func wipe() {
        password = String(repeating: "\0", count: password.count)
        password = ""
    }

    /// For the tests: never the password, never its length.
    var testState: [String: Any] {
        [
            "stage": stage.rawValue, "peer": peer.name, "ssid": ssid, "detected": detected?.rawValue ?? "", "plan": String(describing: plan),
            "refusal": refusal ?? "", "problem": problem ?? "", "needsPassword": needsPassword, "keychainAvailable": keychainAvailable,
            "remember": remember, "rememberedFound": rememberedFound, "askedLocation": askedLocation, "passwordTyped": !password.isEmpty,
            "warning": SuperDropShareText.keepWarning(computer: peer.name),
        ]
    }
}

// MARK: the sheet

struct SuperDropShareSheetView: View {
    @Bindable var draft: SuperDropShareDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Share Wi-Fi with \(draft.peer.name)"))
                .font(.headline)
                .accessibilityIdentifier("superdrop.share.sheet.title")
            if draft.stage == .intro {
                Text(SuperDropShareText.locationSentence)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.share.sheet.location")
                Spacer(minLength: 0)
                HStack {
                    Button(String(localized: "Cancel")) { draft.cancel() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("superdrop.share.sheet.cancel")
                    Spacer()
                    Button(String(localized: "Type the Name Myself")) { draft.skipLocation() }
                        .accessibilityIdentifier("superdrop.share.sheet.type-name")
                    Button(String(localized: "Continue")) { draft.continueToForm() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("superdrop.share.sheet.continue")
                }
            } else {
                form
            }
        }
        .padding(20)
        .frame(width: 460, height: 430, alignment: .topLeading)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Wi-Fi name")).font(.subheadline).foregroundStyle(.secondary)
                TextField("", text: $draft.ssid)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: draft.ssid) { draft.ssidEdited() }
                    .accessibilityLabel(String(localized: "Wi-Fi name"))
                    .accessibilityIdentifier("superdrop.share.sheet.ssid")
            }
            if let refusal = draft.refusal {
                Text(refusal)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.share.sheet.refusal")
            } else {
                if draft.detected == nil || draft.detected == .unknown {
                    Picker(String(localized: "Security"), selection: $draft.security) {
                        Text(String(localized: "Password (WPA2 / WPA3)")).tag(SuperDropShareDraft.SecurityChoice.personal)
                        Text(String(localized: "No password")).tag(SuperDropShareDraft.SecurityChoice.open)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("superdrop.share.sheet.security")
                }
                if draft.needsPassword {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(String(localized: "Wi-Fi password")).font(.subheadline).foregroundStyle(.secondary)
                        SecureField("", text: $draft.password)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel(String(localized: "Wi-Fi password"))
                            .accessibilityIdentifier("superdrop.share.sheet.password")
                    }
                    if draft.keychainAvailable {
                        Toggle(String(localized: "Remember in the Keychain"), isOn: $draft.remember)
                            .accessibilityIdentifier("superdrop.share.sheet.remember")
                    }
                } else {
                    Text(SuperDropShareText.openNote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("superdrop.share.sheet.open-note")
                }
                Toggle(String(localized: "This Wi-Fi has a login page (a hotel or café)"), isOn: $draft.portal)
                    .accessibilityIdentifier("superdrop.share.sheet.portal")
                Text(SuperDropShareText.keepWarning(computer: draft.peer.name))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.share.sheet.warning")
            }
            if let problem = draft.problem, draft.refusal == nil {
                Text(problem)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.share.sheet.problem")
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(String(localized: "Cancel")) { draft.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("superdrop.share.sheet.cancel")
                Button(String(localized: "Share")) { draft.share() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.refusal != nil)
                    .accessibilityIdentifier("superdrop.share.sheet.share")
            }
        }
    }
}

// MARK: the card (both sides)

/// "Maya’s MacBook Pro wants to share the Wi-Fi “Home”. Code 482 913." with Join / Not Now, or the sharer's "Code 482 913 — check that …" with They match / Cancel.
struct SuperDropShareCard: View {
    enum Style: String { case popover, map }

    let session: SuperDropShareSession
    let style: Style

    private var prefix: String { "superdrop.share.\(style.rawValue)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                SuperDropPicture(id: session.peer.id)
                    .frame(width: 30, height: 30)
                    .padding(7)
                    .background(.quaternary, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title)
                        .font(.headline)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(prefix).title")
                    Text(SuperDropMapView.systemName(session.peer.os) + " · " + session.peer.id.shortString)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let code = session.code, session.isActive {
                Text(SuperDropShareText.codeLine(code: code))
                    .font(.title3.monospacedDigit())
                    .accessibilityIdentifier("\(prefix).code")
            }
            Text(session.message)
                .font(.subheadline)
                .foregroundStyle(session.isActive ? Color.secondary : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("\(prefix).message")
            HStack {
                Spacer()
                if session.isActive {
                    if session.locationPending {
                        Button(String(localized: "Not Now")) { session.press(false) }
                            .accessibilityIdentifier("\(prefix).no")
                        Button(String(localized: "Continue")) { session.continueAfterLocationReason() }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("\(prefix).location-continue")
                    } else if session.needsPress {
                        Button(session.role == .joiner ? String(localized: "Not Now") : String(localized: "Cancel")) { session.press(false) }
                            .accessibilityIdentifier("\(prefix).no")
                        Button(session.role == .joiner ? String(localized: "Join") : String(localized: "They match")) { session.press(true) }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("\(prefix).yes")
                    } else if !session.passwordWritten {
                        Button(String(localized: "Cancel")) { session.cancel() }
                            .accessibilityIdentifier("\(prefix).cancel")
                    }
                } else {
                    Button(String(localized: "Done")) { session.dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("\(prefix).done")
                }
            }
        }
        .padding(style == .map ? 16 : 14)
        .frame(width: style == .map ? 460 : 360, alignment: .leading)
        .modifier(CardBackground(isMap: style == .map))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Question: \(session.title)"))
        .accessibilityIdentifier(prefix)
    }
}
