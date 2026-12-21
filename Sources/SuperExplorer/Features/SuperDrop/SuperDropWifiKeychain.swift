import Foundation
import Security
import SuperExplorerCore

// NB14 (rule book §21.7): "Remember in the Keychain" — the one place a Wi-Fi password may be kept, and only when the person chose it. Never a file (outside the
// e2e stand-in, which is a file of a test's own folder and says so), never a setting, never the history.

@MainActor
protocol SuperDropWifiKeychain: AnyObject {
    /// Remembering is offered at all: only with the Keychain in use (a build with a Team ID) or the e2e stand-in.
    var isAvailable: Bool { get }
    var name: String { get }
    func load(ssid: String) -> SuperDropWifiSecret?
    func save(ssid: String, secret: SuperDropWifiSecret)
    func forget(ssid: String)
}

enum SuperDropWifiKeychains {
    @MainActor static func make(environment: AppEnvironment) -> any SuperDropWifiKeychain {
        if environment.isE2E { return SuperDropFakeWifiKeychain(file: environment.userData.appendingPathComponent("superdrop/e2e-wifi-keychain.json")) }
        return SuperDropSystemWifiKeychain(available: AppTrust.ownTeamID() != nil)
    }
}

/// The login keychain: a generic password per network name, service `app.superexplorer.superdrop.wifi`. **Available only to a build signed with a Team ID**, as
/// the Super Drop identity is (a differently signed build asks a Keychain question the person never expected). Not run in development.
@MainActor
final class SuperDropSystemWifiKeychain: SuperDropWifiKeychain {
    let name = "keychain"
    let isAvailable: Bool
    private static let service = "app.superexplorer.superdrop.wifi"

    init(available: Bool) { isAvailable = available }

    private func query(_ ssid: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: ssid]
    }

    func load(ssid: String) -> SuperDropWifiSecret? {
        guard isAvailable else { return nil }
        var q = query(ssid)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return SuperDropWifiSecret(bytes: [UInt8](data))
    }

    func save(ssid: String, secret: SuperDropWifiSecret) {
        guard isAvailable else { return }
        let data = secret.withBytes { Data($0) }
        let update = [kSecValueData as String: data]
        if SecItemUpdate(query(ssid) as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = query(ssid)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func forget(ssid: String) {
        guard isAvailable else { return }
        SecItemDelete(query(ssid) as CFDictionary)
    }
}

/// The e2e stand-in for the Keychain: a file in the test's own user-data folder (never a real Keychain, never the real login keychain's question).
@MainActor
final class SuperDropFakeWifiKeychain: SuperDropWifiKeychain {
    let name = "stand-in"
    let isAvailable = true
    private let file: URL
    /// How often something was saved (test state; never what).
    private(set) var saves = 0

    init(file: URL) { self.file = file }

    private func read() -> [String: String] {
        guard let data = try? Data(contentsOf: file), let json = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
        return json
    }

    private func write(_ json: [String: String]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: json) { try? data.write(to: file, options: .atomic) }
    }

    func load(ssid: String) -> SuperDropWifiSecret? { read()[ssid].map { SuperDropWifiSecret($0) } }

    func save(ssid: String, secret: SuperDropWifiSecret) {
        saves += 1
        var json = read()
        json[ssid] = secret.withText { $0 }
        write(json)
    }

    func forget(ssid: String) {
        var json = read()
        json[ssid] = nil
        write(json)
    }

    /// The names that are kept (test state).
    var names: [String] { read().keys.sorted() }
}
