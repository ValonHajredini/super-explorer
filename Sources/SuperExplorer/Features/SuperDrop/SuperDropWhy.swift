import AppKit
import Foundation
import Network
import SuperExplorerCore
import SwiftUI

/// NB12 (rule book §19.1): "Why can't I see the other computer?" The panel on the map that runs the checks in their fixed order and offers the one fix of each.
/// Nothing here starts Super Drop, browses, listens or asks macOS a question: it only reads what the service already knows, and — while the panel is open
/// and never more than once in 30 s — what the Mac's firewall and routes say (no password, nothing written).
@MainActor @Observable
final class SuperDropWhyModel {
    static let shared = SuperDropWhyModel()

    private(set) var isOpen = false
    private(set) var checks: [SuperDropCheck] = []
    private(set) var firewall: SuperDropFact = .unknown
    private(set) var vpn: SuperDropFact = .unknown
    private(set) var firewallRead: Date?
    private(set) var isReading = false
    /// Test state: how often the system was asked (firewall, routes), how often the checks were made, which fixed addresses "Open … Settings" went to.
    private(set) var firewallReads = 0
    private(set) var recomputes = 0
    private(set) var settingsOpened: [String] = []
    private(set) var lastFacts: SuperDropDiagnosisFacts?

    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var activeObserver: (any NSObjectProtocol)?

    static let cacheSeconds = 30.0
    /// The fixed places the two "Open … Settings" buttons go to (§19.1.2, §19.1.3). Never built from data.
    static let privacyURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
    static let firewallURL = "x-apple.systempreferences:com.apple.Network-Settings.extension"

    private init() {}

    var firstProblem: SuperDropCheck? { SuperDropDiagnosis.firstProblem(checks) }

    // MARK: open / close

    func open() {
        guard !isOpen else { return refresh(force: false) }
        isOpen = true
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(force: true) }
        }
        tick = Task { [weak self] in
            // the 15 seconds of looking pass by themselves: the checks are made again every second while the panel is open
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.recompute()
            }
        }
        recompute()
        refresh(force: false)
    }

    func close() {
        isOpen = false
        tick?.cancel()
        tick = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
    }

    func toggle() { isOpen ? close() : open() }

    /// The network changed, the app came forward, or the person pressed Check Again: read what the system says again (a cached answer is only kept while it is fresh).
    func networkChanged() { if isOpen { refresh(force: true) } }

    // MARK: facts

    private struct Seams: Decodable {
        var localNetwork: String?
        var firewall: String?
        var vpn: String?
        var network: String?
    }

    /// Under e2e the facts a test cannot make (a refused permission, a firewall, a VPN) come from `<SE_USER_DATA>/e2e-superdrop-facts.json`.
    private func seams() -> Seams? {
        let environment = AppServices.shared.environment
        guard environment.isE2E else { return nil }
        let file = environment.userData.appendingPathComponent("e2e-superdrop-facts.json")
        guard let data = try? Data(contentsOf: file) else { return Seams() }
        return (try? JSONDecoder().decode(Seams.self, from: data)) ?? Seams()
    }

    func refresh(force: Bool) {
        guard isOpen else { return }
        let seams = seams()
        let real = seams == nil || seams?.firewall == "real" || seams?.vpn == "real"
        guard real else { return recompute() }
        if !force, let firewallRead, Date().timeIntervalSince(firewallRead) < Self.cacheSeconds { return recompute() }
        guard !isReading else { return }
        isReading = true
        firewallReads += 1
        let executable = Bundle.main.executablePath ?? ""
        Task {
            let (firewall, vpn) = await Self.readSystem(executable: executable)
            self.firewall = firewall
            self.vpn = vpn
            self.firewallRead = Date()
            self.isReading = false
            self.recompute()
        }
    }

    /// Off the main thread, every helper bounded (never a bare `waitUntilExit`); no password, nothing written.
    @concurrent private static func readSystem(executable: String) async -> (SuperDropFact, SuperDropFact) {
        func run(_ path: String, _ arguments: [String]) -> String? {
            let outcome = BoundedProcess.run(executable: URL(fileURLWithPath: path), arguments: arguments, timeout: 4, captureOutput: true)
            guard outcome.succeeded else { return nil }
            return String(data: outcome.output, encoding: .utf8)
        }
        let tool = "/usr/libexec/ApplicationFirewall/socketfilterfw"
        let state = run(tool, ["--getglobalstate"])
        let all = run(tool, ["--getblockall"])
        let app = executable.isEmpty ? nil : run(tool, ["--getappblocked", executable])
        let firewall = SuperDropSystemFacts.firewallBlocks(globalState: state, blockAll: all, appBlocked: app)
        var vpn = SuperDropSystemFacts.vpnTakesTraffic(routes: run("/usr/sbin/netstat", ["-rn", "-f", "inet"]) ?? "")
        if vpn != .yes, let list = run("/usr/sbin/scutil", ["--nc", "list"]), SuperDropSystemFacts.vpnConnected(ncList: list) { vpn = .yes }
        return (firewall, vpn)
    }

    func recompute() {
        var facts = SuperDropService.shared.serviceFacts()
        facts.firewallBlocks = firewall
        facts.vpnOn = vpn
        if let seams = seams() {
            facts.firewallBlocks = seams.firewall == "real" ? firewall : Self.fact(seams.firewall, yes: ["blockAll", "appBlocked", "blocked"], no: ["off", "allowed"], default: .no)
            facts.vpnOn = seams.vpn == "real" ? vpn : Self.fact(seams.vpn, yes: ["on"], no: ["off"], default: .no)
            if seams.localNetwork == "denied" { facts.localNetworkAllowed = .no }
            if seams.localNetwork == "unknown" { facts.localNetworkAllowed = .unknown }
            if seams.network == "none" { facts.onNetwork = .no }
        }
        recomputes += 1
        lastFacts = facts
        let made = SuperDropDiagnosis.checks(for: facts)
        if made != checks { checks = made }
    }

    private static func fact(_ value: String?, yes: [String], no: [String], default fallback: SuperDropFact) -> SuperDropFact {
        guard let value else { return fallback }
        if yes.contains(value) { return .yes }
        if no.contains(value) { return .no }
        return value == "unknown" ? .unknown : fallback
    }

    // MARK: the buttons

    func perform(_ fix: SuperDropFix) {
        switch fix {
        case .openPrivacySettings: openSettings(Self.privacyURL)
        case .openFirewallSettings: openSettings(Self.firewallURL)
        case .changeVisibility: SettingsWindowController.shared.show(paneID: SuperDropBackground.paneID)
        case .connectByAddress: SuperDropConnect.present()
        case .checkForUpdates: _ = CommandDispatcher.shared.run(commandID: "updates.check")
        }
        fixesPressed.append(fix.rawValue)
    }

    private(set) var fixesPressed: [String] = []

    /// A fixed address; recorded, never opened, under e2e (a test never changes the owner's real settings).
    private func openSettings(_ address: String) {
        settingsOpened.append(address)
        guard !AppServices.shared.environment.isE2E, let url = URL(string: address) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: the link and the panel

/// "Don't see a computer?" under the map (§19.1): a quiet link; it is the only thing that is there before the panel is asked for.
struct SuperDropWhyLine: View {
    let why: SuperDropWhyModel

    var body: some View {
        HStack(spacing: 14) {
            Button(why.isOpen ? String(localized: "Hide the checks") : String(localized: "Don’t see a computer?")) { why.toggle() }
                .buttonStyle(.link)
                .accessibilityIdentifier("superdrop.why")
            if let connecting = SuperDropConnect.shared.connecting {
                Text(String(localized: "Connecting to \(connecting)…"))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("superdrop.connecting")
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }
}

struct SuperDropWhyPanel: View {
    let why: SuperDropWhyModel
    /// The room the map has for the card: the rows scroll when they do not fit.
    var maxHeight: CGFloat = .infinity
    @State private var rowsHeight: CGFloat = 0

    /// What the card keeps for its title row, its padding and its distance from the top.
    private static let chrome: CGFloat = 16 * 2 + 28 + 10 + 12 + 12

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(String(localized: "Why can’t I see a computer?")).font(.headline)
                Spacer()
                Button(String(localized: "Check Again")) { why.refresh(force: true) }
                    .controlSize(.small)
                    .accessibilityIdentifier("superdrop.why.again")
                Button { why.close() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(String(localized: "Close"))
                    .accessibilityIdentifier("superdrop.why.close")
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(why.checks) { check in
                        row(check)
                    }
                }
                .background(GeometryReader { geometry in Color.clear.preference(key: SuperDropWhyRowsHeight.self, value: geometry.size.height) })
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: rowsHeight > 0 ? max(60, min(rowsHeight, maxHeight - Self.chrome)) : nil)
            .onPreferenceChange(SuperDropWhyRowsHeight.self) { rowsHeight = $0 }
            .accessibilityIdentifier("superdrop.why.rows")
        }
        .padding(16)
        .frame(width: 520)
        // a plain system card: the checks must stay readable over the map, which fades behind them (no glass on the node discs' glass)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.separator, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("superdrop.why.panel")
        .padding(.top, 12)
    }

    private func symbol(_ status: SuperDropCheckStatus) -> (String, Color) {
        switch status {
        case .ok: ("checkmark.circle.fill", .green)
        case .problem: ("xmark.circle.fill", .red)
        case .unknown: ("questionmark.circle", .secondary)
        }
    }

    private func row(_ check: SuperDropCheck) -> some View {
        let (name, color) = symbol(check.status)
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: name)
                .foregroundStyle(color)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                // every row names its check (§19.1): the name is what "Fix “…” first" points at
                Text(check.id.name)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("superdrop.why.name:\(check.id.rawValue)")
                Text(check.sentence)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("superdrop.why.sentence:\(check.id.rawValue)")
                ForEach(Array(check.details.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let fix = check.fix {
                    Button(fix.title) { why.perform(fix) }
                        .controlSize(.small)
                        .accessibilityIdentifier("superdrop.why.fix:\(check.id.rawValue)")
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "\(check.id.name), \(statusWord(check.status)): \(check.sentence)"))
        .accessibilityIdentifier("superdrop.why.check:\(check.id.rawValue)")
    }

    private func statusWord(_ status: SuperDropCheckStatus) -> String {
        switch status {
        case .ok: String(localized: "All right")
        case .problem: String(localized: "Problem")
        case .unknown: String(localized: "Can’t tell")
        }
    }
}

private struct SuperDropWhyRowsHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
