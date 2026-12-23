import Foundation
import ServiceManagement

/// NB3b: the login item that is the helper (`Contents/Library/LoginItems/<helper>.app`, registered with `SMAppService.loginItem`).
///
/// What the person sees in System Settings ▸ General ▸ Login Items is the helper's name; `requiresApproval` is the state in which they
/// have not allowed it there (or switched it off): X8's login row shows the same line and "Open Login Items Settings…".
public enum SuperDropLoginStatus: String, Sendable, Equatable {
    case off, on, needsApproval, unavailable
}

public protocol SuperDropLoginItem: AnyObject, Sendable {
    var status: SuperDropLoginStatus { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
    /// "system" | "file" — what the test state says.
    var kind: String { get }
}

/// The real one.
public final class SuperDropSystemLoginItem: SuperDropLoginItem {
    private let identifier: String
    public init(identifier: String) { self.identifier = identifier }
    public let kind = "system"

    private var service: SMAppService { SMAppService.loginItem(identifier: identifier) }

    public var status: SuperDropLoginStatus {
        switch service.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        case .notRegistered: .off
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }

    public func register() throws { try service.register() }
    public func unregister() throws { try service.unregister() }
    public func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// Under `SE_E2E=1`: a file `<user data>/superdrop/e2e-login-item.json` stands in for the system's list, read and written by the app AND by
/// the helper (two processes), so a test sees the helper's "Turn Off" unregister what the app registered. Nothing real is ever registered.
public final class SuperDropFileLoginItem: SuperDropLoginItem, @unchecked Sendable {
    public let kind = "file"
    private let url: URL
    private let lock = NSLock()

    public struct Record: Codable, Equatable, Sendable {
        public var status: String = SuperDropLoginStatus.off.rawValue
        /// What the next `register()` gives (a test says `needsApproval`).
        public var nextRegister: String?
        public var registers = 0
        public var unregisters = 0
        public var settingsOpened = 0
        public var failNext = false
        public init() {}

        /// A test writes only the keys it cares about (`{"nextRegister": "needsApproval"}`); the rest keeps its default.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            status = (try? c.decodeIfPresent(String.self, forKey: .status)) ?? SuperDropLoginStatus.off.rawValue
            nextRegister = try? c.decodeIfPresent(String.self, forKey: .nextRegister)
            registers = (try? c.decodeIfPresent(Int.self, forKey: .registers)) ?? 0
            unregisters = (try? c.decodeIfPresent(Int.self, forKey: .unregisters)) ?? 0
            settingsOpened = (try? c.decodeIfPresent(Int.self, forKey: .settingsOpened)) ?? 0
            failNext = (try? c.decodeIfPresent(Bool.self, forKey: .failNext)) ?? false
        }
    }

    public init(userData: URL) { url = userData.appendingPathComponent("superdrop/e2e-login-item.json") }

    public var record: Record {
        lock.withLock { (try? JSONDecoder().decode(Record.self, from: Data(contentsOf: url))) ?? Record() }
    }

    private func update(_ change: (inout Record) -> Void) {
        lock.withLock {
            var current = (try? JSONDecoder().decode(Record.self, from: Data(contentsOf: url))) ?? Record()
            change(&current)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? JSONEncoder().encode(current).write(to: url, options: .atomic)
        }
    }

    public var status: SuperDropLoginStatus { SuperDropLoginStatus(rawValue: record.status) ?? .off }

    public struct Refused: Error, CustomStringConvertible {
        public var description: String { "The system would not register the helper." }
    }

    public func register() throws {
        var refuse = false
        update {
            if $0.failNext {
                $0.failNext = false
                refuse = true
                return
            }
            $0.registers += 1
            $0.status = $0.nextRegister ?? SuperDropLoginStatus.on.rawValue
        }
        if refuse { throw Refused() }
    }

    public func unregister() throws {
        update {
            $0.unregisters += 1
            $0.status = SuperDropLoginStatus.off.rawValue
        }
    }

    public func openSystemSettings() { update { $0.settingsOpened += 1 } }
}
