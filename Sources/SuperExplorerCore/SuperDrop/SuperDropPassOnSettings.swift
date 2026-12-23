import Foundation

// NB16 (rule book §23.10): the switch "Help pass signals on", shared by the app and the login helper so they cannot disagree.

/// Settings namespace `superdrop-passon`. `help == nil` is the default: on only for someone who already agreed to the helper and Bluetooth (NB15's two switches).
public struct SuperDropPassOnSettings: Codable, Equatable, Sendable {
    public static let namespace = "superdrop-passon"
    public var help: Bool?
    public init(help: Bool? = nil) { self.help = help }
}

public enum SuperDropPassOnSwitch {
    /// The person's choice, else the default (both of NB15's switches on).
    public static func helpOn(stored: SuperDropPassOnSettings, bothNB15SwitchesOn: Bool) -> Bool { stored.help ?? bothNB15SwitchesOn }

    /// Whether the LOGIN HELPER carries signals for others right now (§23.10). Every condition must hold, and any one going false stops it at once:
    /// "Help pass signals on", both of NB15's switches (the helper's radio exists only then), a Mac that is awake, and a network that is not "Nobody" (§16).
    public static func helperPasses(
        stored: SuperDropPassOnSettings, backgroundSwitch: Bool, bluetoothSwitch: Bool, asleep: Bool, mode: SuperDropVisibility
    ) -> Bool {
        guard backgroundSwitch, bluetoothSwitch, !asleep, mode != .nobody else { return false }
        return helpOn(stored: stored, bothNB15SwitchesOn: true)
    }
}
