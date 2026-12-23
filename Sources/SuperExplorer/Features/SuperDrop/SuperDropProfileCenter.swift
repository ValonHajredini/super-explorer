import AppKit
import Observation
import SuperExplorerCore

/// NB10 (rule book §17.6): this Mac's own name and colour on the map, as the others see them. One `@Observable` for Settings, this Mac's menu on the
/// map and the test state; the value is kept in settings namespace `superdrop-me` (the login helper reads the same file, read only). A change is
/// announced within a moment (`SuperDropService.profileChanged`) and the helper is told by the same distributed signal NB9 uses for its choice.
@MainActor
@Observable
final class SuperDropProfileCenter {
    static let shared = SuperDropProfileCenter()

    @ObservationIgnored let store: SuperDropProfileStore
    private(set) var profile: SuperDropProfile
    /// How often the person changed it (test state).
    private(set) var changes = 0

    private init() {
        store = SuperDropProfileStore(settings: AppServices.shared.settings)
        profile = store.profile()
    }

    /// The text field's content as typed: cut at the 63-byte limit (never in the middle of a character), controls and direction marks removed.
    /// The ends are trimmed when the field is left, not on every key (a space typed between two words must stay).
    static func typed(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { SuperDropName.clean(String($0)) == String($0) || $0 == " " }
        var kept = String.UnicodeScalarView()
        var bytes = 0
        for scalar in scalars {
            let size = String(scalar).utf8.count
            if bytes + size > SuperDropHello.maxNameBytes { break }
            kept.append(scalar)
            bytes += size
        }
        return String(kept)
    }

    /// The name to announce is what the field holds (an empty field = the computer's name). Returns the field's text, cut as typed.
    @discardableResult
    func setName(_ text: String) -> String {
        let shown = Self.typed(text)
        let wanted = SuperDropProfile.normalized(name: shown)
        apply { $0.name = wanted }
        return shown
    }

    /// One of the eight hue names, or `nil` for Automatic.
    func setColour(_ name: String?) {
        let wanted = name.flatMap { SuperDropIdenticon.hueName(chosen: $0) }
        apply { $0.colour = wanted }
    }

    private func apply(_ change: (inout SuperDropProfile) -> Void) {
        let before = profile
        profile = store.update(change)
        guard profile != before else { return }
        changes += 1
        SuperDropService.shared.profileChanged()
        DistributedNotificationCenter.default().postNotificationName(SuperDropHandOverSignal.settingChanged, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// The colour the picture of this Mac is drawn in (index into the eight names): the chosen one, else the ID's.
    func hueIndex(for id: SuperDropID) -> Int { SuperDropIdenticon(id: id, chosen: profile.colour).drawnHueIndex }
}
