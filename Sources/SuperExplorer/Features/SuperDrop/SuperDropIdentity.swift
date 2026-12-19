import CryptoKit
import Foundation
import IOKit
import IOKit.ps
import Security
import SuperExplorerCore
import SystemConfiguration

/// What is kept of this computer's identity: the private key (P-256, 32 raw bytes) and the hardware it was made on (rule book §3.3).
struct SuperDropStoredIdentity: Codable, Equatable {
    var privateKey: Data
    var hardwareID: String?
}

/// Where the key lives (`SuperDropKeyStoreChoice`): the Keychain in a build signed with a Team ID (the Developer ID release); a file in
/// the app's own user-data folder in every other build — an ad-hoc development build, which a Keychain item would block with a question
/// after each rebuild — and always under `SE_E2E=1`, so a test never touches the developer's Keychain (and never raises its prompt).
protocol SuperDropKeyStore: AnyObject {
    /// "keychain" | "file" — what `features.superdrop.keyStore` says.
    var name: String { get }
    /// `nil` = nothing stored yet. Throws when something IS there (or may be) that cannot be read: the caller must NOT make a new key then.
    func load() throws -> SuperDropStoredIdentity?
    func save(_ identity: SuperDropStoredIdentity) throws
}

struct SuperDropKeyStoreError: Error, CustomStringConvertible {
    var description: String
}

/// `<user data>/superdrop/identity.json` (mode 0600 in a 0700 folder): `~/Library/Application Support/Super Explorer/superdrop/identity.json`
/// for a build with no Team ID, `<SE_USER_DATA>/superdrop/identity.json` under e2e.
final class SuperDropFileKeyStore: SuperDropKeyStore {
    let name = "file"
    private let url: URL

    init(folder: URL) { url = folder.appendingPathComponent("superdrop/identity.json") }

    func load() throws -> SuperDropStoredIdentity? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { return try JSONDecoder().decode(SuperDropStoredIdentity.self, from: Data(contentsOf: url)) } catch {
            throw SuperDropKeyStoreError(description: "The identity file cannot be read: \(error.localizedDescription)")
        }
    }

    func save(_ identity: SuperDropStoredIdentity) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // written under a name of its own with mode 0600 from the first byte (the key is never readable by others, not even for a moment),
        // then moved into place in one step: a crash mid-write leaves the old file, never half a key
        let temporary = folder.appendingPathComponent(".identity-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: try JSONEncoder().encode(identity), attributes: [.posixPermissions: 0o600])
        else { throw SuperDropKeyStoreError(description: "The identity file could not be written.") }
        guard rename(temporary.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            throw SuperDropKeyStoreError(description: "The identity file could not be put in place (error \(code)).")
        }
    }
}

/// One generic-password item in the user's login Keychain: service `app.superexplorer.superdrop.identity`, account `identity`, the
/// JSON of `SuperDropStoredIdentity` as its data. The login keychain (file-based) is used, not the data-protection one: that needs
/// a `keychain-access-groups` entitlement, which an ad-hoc signed development build cannot have (-34018).
///
/// **Used only by a build signed with a Team ID** (`SuperDropKeyStoreChoice`). An item is readable without a question by the app that created it. A **new build of a development
/// (ad-hoc signed) app is a different program to the Keychain** (the ad-hoc identity is the file's hash), so after a rebuild macOS asks
/// once "Super Explorer wants to use your confidential information stored in 'Super Drop' in your keychain" — Deny keeps the old ID
/// untouched (`load` throws, no new key is made over it). A Developer ID build keeps access across updates (same signing identity).
final class SuperDropKeychainKeyStore: SuperDropKeyStore {
    let name = "keychain"
    static let service = "app.superexplorer.superdrop.identity"
    static let account = "identity"
    private let service: String

    init(service: String = SuperDropKeychainKeyStore.service) { self.service = service }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: Self.account]
    }

    func load() throws -> SuperDropStoredIdentity? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else {
            throw SuperDropKeyStoreError(description: "The Keychain would not give the Super Drop key (status \(status)).")
        }
        do { return try JSONDecoder().decode(SuperDropStoredIdentity.self, from: data) } catch {
            throw SuperDropKeyStoreError(description: "The stored Super Drop key cannot be read: \(error.localizedDescription)")
        }
    }

    func save(_ identity: SuperDropStoredIdentity) throws {
        let data = try JSONEncoder().encode(identity)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw SuperDropKeyStoreError(description: "The Keychain would not update the key (status \(status)).") }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "Super Drop"
        add[kSecAttrDescription as String] = "Super Explorer: this computer's Super Drop key"
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw SuperDropKeyStoreError(description: "The Keychain would not store the key (status \(added)).") }
    }
}

/// This computer's identity for the session: the key and the ID it gives (rule book §3).
struct SuperDropIdentity {
    let key: P256.Signing.PrivateKey
    let id: SuperDropID
    /// The key was made now (first start, or a clone's new key), not read.
    let isNew: Bool

    /// Read the key (when it is this machine's), else make one and keep it.
    /// - Throws: when the store holds something it cannot read — a new key would silently replace an ID the user may want back.
    static func loadOrCreate(store: SuperDropKeyStore, hardwareID: String?) throws -> SuperDropIdentity {
        let stored = try store.load()
        var usable: P256.Signing.PrivateKey?
        if let stored {
            // something is stored but it is no key: never a new key over it (§3.3) — the person may want that ID back
            guard let key = try? P256.Signing.PrivateKey(rawRepresentation: stored.privateKey) else {
                throw SuperDropKeyStoreError(description: "The stored Super Drop key is not a valid key, so it was left alone.")
            }
            usable = key
        }
        let verdict = SuperDropCloneRule.verdict(hasKey: usable != nil, storedHardware: stored?.hardwareID, currentHardware: hardwareID)
        if verdict == .keep, let usable, let id = SuperDropID.make(publicKeyX963: usable.publicKey.x963Representation) {
            // a key stored before the hardware ID could be read: give it its machine now
            if stored?.hardwareID == nil, let hardwareID { try? store.save(SuperDropStoredIdentity(privateKey: usable.rawRepresentation, hardwareID: hardwareID)) }
            return SuperDropIdentity(key: usable, id: id, isNew: false)
        }
        let key = P256.Signing.PrivateKey()
        guard let id = SuperDropID.make(publicKeyX963: key.publicKey.x963Representation) else {
            throw SuperDropKeyStoreError(description: "The new key has no ID.")
        }
        try store.save(SuperDropStoredIdentity(privateKey: key.rawRepresentation, hardwareID: hardwareID))
        return SuperDropIdentity(key: key, id: id, isNew: true)
    }
}

/// What the Mac itself says about itself (rule book §3.3, §2.2).
enum SuperDropMachine {
    /// The hardware UUID (`IOPlatformUUID`): the same for every copy of the app on this Mac, different on another one — what tells a cloned
    /// disk from the original. `nil` when it cannot be read.
    static func hardwareID() -> String? {
        let environment = AppServices.shared.environment
        if environment.isE2E, let override = environment.superDropHardwareID { return override }
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/")
        guard entry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        let value = IORegistryEntryCreateCFProperty(entry, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return value as? String
    }

    /// "Anna's MacBook Pro": the name in System Settings ▸ General ▸ Sharing.
    static func computerName() -> String {
        let environment = AppServices.shared.environment
        if environment.isE2E, let name = environment.superDropName { return name }
        if let name = SCDynamicStoreCopyComputerName(nil, nil) as String?, !name.isEmpty { return name }
        return Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }

    /// The model hint `md`: "MacBook" for a Mac that has a battery, else "Mac" (an Apple silicon Mac's `hw.model` — "Mac15,6" — says nothing).
    static func modelHint() -> String {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return "Mac" }
        for source in list {
            if let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            {
                return "MacBook"
            }
        }
        return "Mac"
    }
}
