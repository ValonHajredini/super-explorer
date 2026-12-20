import Foundation

/// NB10 (rule book §17.6): the name and the colour the person chose for this computer in Settings ▸ Super Drop. **A local setting** (the app writes it, the
/// login helper only reads it); what goes on the wire is the hello's `n` and `c`.
public struct SuperDropProfile: Codable, Equatable, Sendable {
    /// Cleaned (§2.2) and at most 63 bytes. `nil` = the computer name of the system, as before NB10.
    public var name: String?
    /// One of `SuperDropIdenticon.hueNames`; `nil` = "Automatic": the colour of the ID.
    public var colour: String?

    public init(name: String? = nil, colour: String? = nil) {
        self.name = Self.normalized(name: name ?? "")
        self.colour = colour.flatMap { SuperDropIdenticon.hueName(chosen: $0) }
    }

    private enum CodingKeys: String, CodingKey { case name, colour }

    public init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        let name = (try? c?.decodeIfPresent(String.self, forKey: .name)) ?? nil
        let colour = (try? c?.decodeIfPresent(String.self, forKey: .colour)) ?? nil
        self.init(name: name, colour: colour)
    }

    /// What a typed name becomes: §2.2's cleaning, then cut to 63 bytes on a scalar boundary and trimmed again; nothing left = `nil` (use the computer name).
    /// Unlike `SuperDropName.forWire` an empty name stays empty here — it means "the computer name", not "Computer".
    public static func normalized(name text: String) -> String? {
        let cleaned = SuperDropName.clean(text)
        guard !cleaned.isEmpty else { return nil }
        return SuperDropName.forWire(cleaned)
    }

    /// Whether typing more would be cut: the cleaned text is at the 63-byte limit (the Settings field says so).
    public static func isAtLimit(_ text: String) -> Bool {
        let cleaned = SuperDropName.clean(text)
        return cleaned.utf8.count >= SuperDropHello.maxNameBytes
    }

    /// The name this computer announces: the chosen one, else the system's computer name, else "Computer" + the short ID.
    public func effectiveName(computerName: String, id: SuperDropID) -> String {
        if let name { return name }
        let system = SuperDropName.clean(computerName)
        return system.isEmpty ? SuperDropName.fallback(for: id) : system
    }
}

/// Where it lives: settings namespace `superdrop-me`.
public struct SuperDropProfileStore: Sendable {
    public static let namespace = "superdrop-me"
    private let settings: SettingsStore
    public let readOnly: Bool

    public init(settings: SettingsStore, readOnly: Bool = false) {
        self.settings = settings
        self.readOnly = readOnly
    }

    public func profile() -> SuperDropProfile { settings.get(Self.namespace, fallback: SuperDropProfile()) }

    @discardableResult
    public func update(_ change: (inout SuperDropProfile) -> Void) -> SuperDropProfile {
        var profile = profile()
        guard !readOnly else { return profile }
        let before = profile
        change(&profile)
        profile = SuperDropProfile(name: profile.name, colour: profile.colour)
        if profile != before { try? settings.set(Self.namespace, profile) }
        return profile
    }
}
