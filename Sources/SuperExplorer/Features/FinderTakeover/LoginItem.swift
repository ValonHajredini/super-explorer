import ServiceManagement

/// "Open Super Explorer at login": `SMAppService.mainApp`, and the checkbox reads its status back — what System Settings ▸ General ▸
/// Login Items shows is what the checkbox shows, whoever changed it last.
enum LoginItemStatus: String, Equatable {
    case off
    case on
    /// Registered, but the user has to allow it in System Settings ▸ General ▸ Login Items first.
    case needsApproval
    /// The app cannot be a login item (not installed in a place macOS accepts).
    case unavailable
}

protocol LoginItemService: AnyObject {
    var status: LoginItemStatus { get }
    /// Register / unregister. Throws what the system says.
    func set(_ on: Bool) throws
    func openSystemSettings()
}

final class SystemLoginItem: LoginItemService {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        case .notRegistered: .off
        case .notFound: .unavailable
        @unknown default: .off
        }
    }

    func set(_ on: Bool) throws {
        if on {
            guard SMAppService.mainApp.status != .enabled else { return }
            try SMAppService.mainApp.register()
        } else {
            guard SMAppService.mainApp.status != .notRegistered else { return }
            try SMAppService.mainApp.unregister()
        }
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// Under `SE_E2E=1`: a login item that lives in the test (a real one would stay on the developer's Mac).
final class FakeLoginItem: LoginItemService {
    private(set) var status: LoginItemStatus = .off
    private(set) var settingsOpened = 0
    /// What a test makes the system answer to the next switch on.
    var nextOnResult: LoginItemStatus = .on
    var failNext = false

    func set(_ on: Bool) throws {
        if failNext {
            failNext = false
            throw NSError(domain: "FakeLoginItem", code: 1)
        }
        status = on ? nextOnResult : .off
    }

    func openSystemSettings() { settingsOpened += 1 }

    /// The user changed it in System Settings.
    func changeBehindOurBack(_ new: LoginItemStatus) { status = new }
}
